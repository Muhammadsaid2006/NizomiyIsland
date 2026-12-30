import AppKit
import SwiftUI

struct IslandRootView: View {
    @ObservedObject var state: IslandState

    var body: some View {
        let size = state.currentSize
        let isBanner = !state.isExpanded && state.activeNotification != nil
        let shape = DynamicIslandShape(
            topCornerRadius: state.isExpanded ? 16 : (isBanner ? 12 : 6),
            bottomCornerRadius: state.isExpanded ? 26 : (isBanner ? 22 : 11)
        )

        ZStack(alignment: .top) {
            // Pure OLED black island body with subtle dynamic accent border & glow
            shape
                .fill(Color.black)
                .shadow(
                    color: glowColor.opacity(state.isExpanded ? 0.32 : (isBanner || state.showingPowerBanner ? 0.35 : 0.0)),
                    radius: state.isExpanded ? 22 : 12,
                    x: 0,
                    y: state.isExpanded ? 10 : 5
                )
                .overlay(
                    shape.stroke(
                        borderColor,
                        lineWidth: (state.showingPowerBanner || isBanner) ? 1.15 : (state.isExpanded ? 0.8 : 0.0)
                    )
                )

            if state.isExpanded {
                expandedBody
                    .padding(.top, state.notchHeight + 4)
                    .padding(.horizontal, 26)
                    .padding(.bottom, 14)
                    .transition(.opacity.combined(with: .scale(scale: 0.95, anchor: .top)))
            } else if let banner = state.activeNotification {
                notificationPillView(banner)
                    .padding(.top, state.notchHeight - 4)
                    .padding(.horizontal, 18)
                    .padding(.bottom, 8)
                    .transition(.opacity.combined(with: .scale(scale: 0.92, anchor: .top)))
            } else {
                compactWingsView
                    .frame(height: state.notchHeight)
                    .padding(.horizontal, 12)
                    .transition(.opacity)
            }
        }
        .frame(width: size.width, height: size.height, alignment: .top)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .animation(.spring(response: 0.34, dampingFraction: 0.78), value: state.isExpanded)
        .animation(.spring(response: 0.34, dampingFraction: 0.78), value: state.showLyricsDrawer)
        .animation(.spring(response: 0.34, dampingFraction: 0.78), value: state.selectedTab)
        .animation(.spring(response: 0.34, dampingFraction: 0.76), value: state.activeNotification?.id)
        .animation(.spring(response: 0.32, dampingFraction: 0.74), value: state.showingPowerBanner)
        .animation(.spring(response: 0.32, dampingFraction: 0.76), value: state.timerRunning)
        .animation(.spring(response: 0.32, dampingFraction: 0.78), value: state.track.isPlaying)
        .animation(.spring(response: 0.30, dampingFraction: 0.80), value: state.activeLyricIndex)
    }

    private var glowColor: Color {
        if state.showingPowerBanner {
            return state.power.isPluggedIn ? .green : .orange
        }
        if state.activeNotification != nil && !state.isExpanded {
            return .blue
        }
        if state.track.isAvailable {
            return state.accentColor
        }
        return .black
    }

    private var borderColor: Color {
        if state.showingPowerBanner {
            return state.power.isPluggedIn ? Color.green.opacity(0.65) : Color.orange.opacity(0.6)
        }
        if state.activeNotification != nil && !state.isExpanded {
            return Color.white.opacity(0.18)
        }
        if state.isExpanded {
            return state.track.isAvailable ? state.accentColor.opacity(0.28) : Color.white.opacity(0.13)
        }
        return .clear
    }

    // MARK: - Compact Wings (Closed Notch)

    private var compactWingsView: some View {
        HStack(spacing: 8) {
            if state.showingPowerBanner {
                Image(systemName: state.power.isPluggedIn ? "bolt.fill" : "battery.50")
                    .font(.system(size: 11.5, weight: .bold))
                    .foregroundColor(state.power.isPluggedIn ? .green : .orange)
                Spacer(minLength: state.notchWidth - 10)
                Text("\(state.power.percent)%")
                    .font(.system(size: 11.5, weight: .bold, design: .rounded))
                    .foregroundColor(state.power.isPluggedIn ? .green : .orange)
            } else if state.showingTimerDone {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 11.5, weight: .bold))
                    .foregroundColor(.green)
                Spacer(minLength: state.notchWidth - 10)
                Text("Tayyor!")
                    .font(.system(size: 11, weight: .bold, design: .rounded))
                    .foregroundColor(.green)
            } else if state.timerRunning {
                Image(systemName: "timer")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.orange)
                Spacer(minLength: state.notchWidth - 10)
                Text(state.timerFormatted())
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundColor(.orange)
            } else if state.track.isPlaying {
                // Left wing: mini album art or note
                if let art = state.artwork {
                    Image(nsImage: art)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: 17, height: 17)
                        .clipShape(RoundedRectangle(cornerRadius: 4.5))
                } else {
                    Image(systemName: "music.note")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundColor(state.accentColor)
                }

                Spacer(minLength: state.notchWidth - 8)

                // Right wing: optional live lyric snippet + audio wave
                if state.compactLyricsTicker, let line = state.currentLyricText, !line.isEmpty {
                    Text(line)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundColor(.white.opacity(0.92))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                AudioWaveView(active: true, accent: state.accentColor)
            } else if state.power.percent <= 20 && !state.power.isPluggedIn {
                Image(systemName: "battery.25")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundColor(.red)
                Spacer(minLength: state.notchWidth - 10)
                Text("\(state.power.percent)%")
                    .font(.system(size: 11, weight: .bold, design: .rounded))
                    .foregroundColor(.red)
            } else {
                Spacer()
            }
        }
    }

    // MARK: - Live Notification Banner Pill

    private func notificationPillView(_ banner: NotificationBanner) -> some View {
        HStack(spacing: 10) {
            if let icon = state.activeNotificationIcon {
                Image(nsImage: icon)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 30, height: 30)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: 8)
                        .fill(Color.blue.opacity(0.25))
                        .frame(width: 30, height: 30)
                    Image(systemName: "bell.badge.fill")
                        .font(.system(size: 14))
                        .foregroundColor(.blue)
                }
            }

            VStack(alignment: .leading, spacing: 1.5) {
                HStack(spacing: 5) {
                    Text(banner.title.isEmpty ? banner.appName : banner.title)
                        .font(.system(size: 11.5, weight: .bold))
                        .foregroundColor(.white)
                        .lineLimit(1)
                    if !banner.appName.isEmpty && banner.appName != banner.title {
                        Text("· \(banner.appName)")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundColor(.white.opacity(0.45))
                            .lineLimit(1)
                    }
                }
                if !banner.body.isEmpty || !banner.subtitle.isEmpty {
                    Text(banner.body.isEmpty ? banner.subtitle : banner.body)
                        .font(.system(size: 10.5))
                        .foregroundColor(.white.opacity(0.8))
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Button {
                state.dismissNotification()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundColor(.white.opacity(0.55))
                    .frame(width: 20, height: 20)
                    .background(Circle().fill(Color.white.opacity(0.10)))
            }
            .buttonStyle(.plain)
        }
        .contentShape(Rectangle())
        .onTapGesture {
            state.openActiveNotification()
        }
    }

    // MARK: - Expanded Body

    private var expandedBody: some View {
        VStack(spacing: 10) {
            headerBar

            switch state.selectedTab {
            case .music:
                musicTabView
            case .timer:
                timerTabView
            case .system:
                systemTabView
            case .settings:
                settingsTabView
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var headerBar: some View {
        HStack(spacing: 8) {
            // Tabs
            HStack(spacing: 4) {
                ForEach(IslandTab.allCases, id: \.self) { tab in
                    Button {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.8)) {
                            state.selectedTab = tab
                        }
                    } label: {
                        Image(systemName: tab.icon)
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundColor(state.selectedTab == tab ? .black : .white.opacity(0.65))
                            .frame(width: 26, height: 21)
                            .background(
                                RoundedRectangle(cornerRadius: 7)
                                    .fill(state.selectedTab == tab ? Color.white : Color.white.opacity(0.10))
                            )
                    }
                    .buttonStyle(.plain)
                }
            }

            Spacer()

            // Right badges: Pin + Clock + Battery
            HStack(spacing: 7) {
                Button {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        state.isPinnedOpen.toggle()
                    }
                } label: {
                    Image(systemName: state.isPinnedOpen ? "pin.fill" : "pin")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(state.isPinnedOpen ? state.accentColor : .white.opacity(0.5))
                        .frame(width: 22, height: 20)
                        .background(Capsule().fill(state.isPinnedOpen ? state.accentColor.opacity(0.2) : Color.white.opacity(0.08)))
                }
                .buttonStyle(.plain)
                .help("Ochiq holda mahkamlash (Pin)")

                Text(state.clockText)
                    .font(.system(size: 12, weight: .bold, design: .rounded))
                    .foregroundColor(.white)

                HStack(spacing: 3) {
                    Image(systemName: state.power.isPluggedIn ? "bolt.fill" : "battery.75")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(batteryColor)
                    Text("\(state.power.percent)%")
                        .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                        .foregroundColor(.white.opacity(0.9))
                }
                .padding(.horizontal, 6.5)
                .padding(.vertical, 2.5)
                .background(Capsule().fill(Color.white.opacity(0.10)))
            }
        }
    }

    // MARK: - Music + 4-Source Lyrics Tab

    private var musicTabView: some View {
        VStack(spacing: 9) {
            // Main Player Card
            VStack(spacing: 9) {
                HStack(spacing: 12) {
                    // Artwork
                    ZStack {
                        if let art = state.artwork {
                            Image(nsImage: art)
                                .resizable()
                                .aspectRatio(contentMode: .fill)
                                .frame(width: 54, height: 54)
                                .clipShape(RoundedRectangle(cornerRadius: 12))
                                .shadow(color: state.accentColor.opacity(0.45), radius: 10, x: 0, y: 3)
                        } else {
                            RoundedRectangle(cornerRadius: 12)
                                .fill(LinearGradient(colors: [state.accentColor.opacity(0.75), Color.white.opacity(0.12)], startPoint: .topLeading, endPoint: .bottomTrailing))
                                .frame(width: 54, height: 54)
                            Image(systemName: "music.note")
                                .font(.system(size: 20, weight: .bold))
                                .foregroundColor(.white)
                        }
                    }

                    // Track title + artist + source app badge
                    VStack(alignment: .leading, spacing: 2.5) {
                        Text(state.track.isAvailable ? state.track.title : "Musiqa o‘ynamayapti")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundColor(.white)
                            .lineLimit(1)

                        Text(state.track.isAvailable
                             ? (state.track.artist.isEmpty ? state.track.appName : state.track.artist)
                             : "Yandex Music, YouTube, Spotify, Apple Music...")
                            .font(.system(size: 11))
                            .foregroundColor(.white.opacity(0.62))
                            .lineLimit(1)

                        if state.track.isAvailable && !state.track.appName.isEmpty {
                            HStack(spacing: 4) {
                                Circle()
                                    .fill(state.track.isPlaying ? state.accentColor : Color.white.opacity(0.35))
                                    .frame(width: 5, height: 5)
                                Text(state.track.appName)
                                    .font(.system(size: 9.5, weight: .medium))
                                    .foregroundColor(.white.opacity(0.45))
                                    .lineLimit(1)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    // Dedicated LYRICS Button right next to the track!
                    Button {
                        state.toggleLyricsDrawer()
                    } label: {
                        VStack(spacing: 2) {
                            if case .loading = state.lyricsState {
                                ProgressView()
                                    .controlSize(.mini)
                                    .tint(.white)
                                    .frame(width: 14, height: 14)
                            } else {
                                Image(systemName: "quote.bubble.fill")
                                    .font(.system(size: 13, weight: .semibold))
                            }
                            Text("Lyrics")
                                .font(.system(size: 8.5, weight: .bold, design: .rounded))
                        }
                        .foregroundColor(state.showLyricsDrawer ? .black : .white.opacity(0.9))
                        .frame(width: 44, height: 42)
                        .background(
                            RoundedRectangle(cornerRadius: 11)
                                .fill(state.showLyricsDrawer ? state.accentColor : Color.white.opacity(0.12))
                        )
                    }
                    .buttonStyle(.plain)
                    .help("Qo‘shiq matnini ochish (LRCLIB · Musixmatch · NetEase · Kugou)")
                }

                // Scrubber + time + controls
                HStack(spacing: 10) {
                    Text(formatDuration(state.liveElapsed))
                        .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                        .foregroundColor(.white.opacity(0.55))
                        .frame(width: 34, alignment: .leading)

                    TrackScrubber(
                        elapsed: state.liveElapsed,
                        duration: state.track.duration,
                        accent: state.accentColor
                    ) { targetSec in
                        state.seek(to: targetSec)
                    }

                    Text(formatDuration(state.track.duration))
                        .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                        .foregroundColor(.white.opacity(0.55))
                        .frame(width: 34, alignment: .trailing)
                }

                // Transport buttons
                HStack(spacing: 26) {
                    Button { state.prevTrack() } label: {
                        Image(systemName: "backward.fill")
                            .font(.system(size: 14))
                            .frame(width: 30, height: 24)
                    }
                    Button { state.playPause() } label: {
                        Image(systemName: state.track.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                            .font(.system(size: 24))
                            .foregroundColor(.white)
                    }
                    Button { state.nextTrack() } label: {
                        Image(systemName: "forward.fill")
                            .font(.system(size: 14))
                            .frame(width: 30, height: 24)
                    }
                }
                .foregroundColor(.white.opacity(state.track.isAvailable ? 0.92 : 0.35))
                .buttonStyle(.plain)
            }
            .padding(11)
            .background(RoundedRectangle(cornerRadius: 16).fill(Color.white.opacity(0.08)))

            // Expandable Synced Lyrics Drawer
            if state.showLyricsDrawer {
                lyricsDrawerView
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }

    private var lyricsDrawerView: some View {
        VStack(spacing: 6) {
            // Lyrics mini toolbar: Source badge + YouTube intro sync offset controls!
            HStack(spacing: 6) {
                switch state.lyricsState {
                case .loaded(let bundle):
                    HStack(spacing: 4) {
                        Circle()
                            .fill(bundle.isSynced ? state.accentColor : Color.orange)
                            .frame(width: 6, height: 6)
                        Text(bundle.source.rawValue)
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundColor(.white.opacity(0.85))
                        Text(bundle.isSynced ? "· Synced" : "· Plain")
                            .font(.system(size: 9))
                            .foregroundColor(.white.opacity(0.5))
                    }
                case .loading:
                    Text("4 bazadan qidirilmoqda...")
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundColor(.white.opacity(0.65))
                case .notFound:
                    Text("Matn topilmadi")
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundColor(.orange.opacity(0.85))
                case .idle:
                    Text("Lyrics")
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundColor(.white.opacity(0.5))
                }

                Spacer()

                // Manual Sync Offset (-1s / 0s / +1s) — fixes YouTube MV intros instantly!
                if case .loaded(let bundle) = state.lyricsState, bundle.isSynced {
                    HStack(spacing: 4) {
                        Button { state.adjustLyricsOffset(-1.0) } label: {
                            Text("-1s").font(.system(size: 9, weight: .bold, design: .monospaced))
                                .padding(.horizontal, 5).padding(.vertical, 2)
                                .background(Capsule().fill(Color.white.opacity(0.12)))
                        }
                        Button { state.resetLyricsOffset() } label: {
                            Text(String(format: "%+.0fs", state.lyricsOffsetSeconds))
                                .font(.system(size: 9, weight: .bold, design: .monospaced))
                                .foregroundColor(state.lyricsOffsetSeconds == 0 ? .white.opacity(0.5) : state.accentColor)
                                .padding(.horizontal, 5).padding(.vertical, 2)
                                .background(Capsule().fill(Color.white.opacity(0.08)))
                        }
                        Button { state.adjustLyricsOffset(1.0) } label: {
                            Text("+1s").font(.system(size: 9, weight: .bold, design: .monospaced))
                                .padding(.horizontal, 5).padding(.vertical, 2)
                                .background(Capsule().fill(Color.white.opacity(0.12)))
                        }
                    }
                    .foregroundColor(.white.opacity(0.85))
                    .buttonStyle(.plain)
                    .help("YouTube klip intro kechikishini to‘g‘rilash")
                }

                Button {
                    state.fetchLyricsForCurrentTrack(force: true)
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundColor(.white.opacity(0.6))
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 2)

            // Lyrics scroll area
            Group {
                switch state.lyricsState {
                case .idle:
                    Text("Qo‘shiq qo‘ysangiz, matni avtomatik shu yerda chiqadi.")
                        .font(.system(size: 11))
                        .foregroundColor(.white.opacity(0.45))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                case .loading:
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small).tint(state.accentColor)
                        Text("LRCLIB · Musixmatch · NetEase · Kugou...")
                            .font(.system(size: 10.5))
                            .foregroundColor(.white.opacity(0.65))
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                case .notFound:
                    Text("Bu trek uchun 4 ta bazada ham matn topilmadi.")
                        .font(.system(size: 11))
                        .foregroundColor(.white.opacity(0.5))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                case .loaded(let bundle):
                    ScrollViewReader { proxy in
                        ScrollView(.vertical, showsIndicators: false) {
                            LazyVStack(alignment: .leading, spacing: 5) {
                                ForEach(bundle.lines) { line in
                                    let isActive = bundle.isSynced && (line.id == state.activeLyricIndex)
                                    let isPast = bundle.isSynced && (line.id < state.activeLyricIndex)
                                    Text(line.text)
                                        .font(.system(size: isActive ? 13 : 11, weight: isActive ? .bold : .medium))
                                        .foregroundColor(
                                            isActive
                                                ? .white
                                                : (isPast ? .white.opacity(0.32) : .white.opacity(0.55))
                                        )
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(.vertical, isActive ? 2 : 0.5)
                                        .id(line.id)
                                        .onTapGesture {
                                            if bundle.isSynced && line.time >= 0 {
                                                state.seek(to: max(0, line.time + state.lyricsOffsetSeconds))
                                            }
                                        }
                                }
                            }
                            .padding(.vertical, 6)
                        }
                        .onChange(of: state.activeLyricIndex) { _, newIdx in
                            if newIdx >= 0 {
                                withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                                    proxy.scrollTo(newIdx, anchor: .center)
                                }
                            }
                        }
                        .onAppear {
                            if state.activeLyricIndex >= 0 {
                                proxy.scrollTo(state.activeLyricIndex, anchor: .center)
                            }
                        }
                    }
                }
            }
            .frame(height: 92)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 15).fill(Color.white.opacity(0.07)))
    }

    // MARK: - Timer Tab

    private var timerTabView: some View {
        HStack(spacing: 14) {
            VStack(spacing: 6) {
                Text(state.timerTotal > 0 ? state.timerFormatted() : "00:00")
                    .font(.system(size: 28, weight: .bold, design: .monospaced))
                    .foregroundColor(state.timerRunning ? .orange : .white)

                HStack(spacing: 10) {
                    Button { state.toggleTimer() } label: {
                        Image(systemName: state.timerRunning ? "pause.fill" : "play.fill")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundColor(.black)
                            .frame(width: 36, height: 24)
                            .background(Capsule().fill(state.timerTotal > 0 ? Color.orange : Color.white.opacity(0.25)))
                    }
                    .buttonStyle(.plain)

                    Button { state.resetTimer() } label: {
                        Image(systemName: "arrow.counterclockwise")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundColor(.white.opacity(0.85))
                            .frame(width: 34, height: 24)
                            .background(Capsule().fill(Color.white.opacity(0.14)))
                    }
                    .buttonStyle(.plain)
                }
            }
            .frame(width: 136)

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                ForEach([1, 5, 15, 25], id: \.self) { mins in
                    Button {
                        state.startTimer(minutes: mins)
                    } label: {
                        Text("\(mins) min")
                            .font(.system(size: 12, weight: .semibold, design: .rounded))
                            .foregroundColor(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 11)
                            .background(RoundedRectangle(cornerRadius: 11).fill(Color.white.opacity(0.12)))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 16).fill(Color.white.opacity(0.08)))
    }

    // MARK: - System + Recent Notifications Tab

    private var systemTabView: some View {
        HStack(spacing: 10) {
            VStack(spacing: 8) {
                statBar(label: "CPU", value: String(format: "%.1f%%", state.stats.cpuPercent), fraction: state.stats.cpuPercent / 100.0, color: .cyan)
                statBar(label: "RAM", value: String(format: "%.1f / %.0fG", state.stats.ramUsedGB, state.stats.ramTotalGB), fraction: state.stats.ramUsedGB / max(1, state.stats.ramTotalGB), color: .purple)
                HStack(spacing: 6) {
                    Text(String(format: "%.0f GB bo‘sh", state.stats.diskFreeGB))
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundColor(.blue)
                    Spacer()
                    Text("Up: \(state.stats.uptimeText)")
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundColor(.white.opacity(0.6))
                }
            }
            .padding(10)
            .frame(width: 175)
            .frame(maxHeight: .infinity)
            .background(RoundedRectangle(cornerRadius: 14).fill(Color.white.opacity(0.08)))

            // Recent notifications list
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Image(systemName: "bell.fill").font(.system(size: 9.5)).foregroundColor(.orange)
                    Text("Oxirgi xabarlar").font(.system(size: 10, weight: .bold)).foregroundColor(.white.opacity(0.75))
                    Spacer()
                }
                if state.notificationHistory.isEmpty {
                    Text(state.notificationsTrusted ? "Hali xabar kelmadi" : "Sozlamadan ruxsat bering")
                        .font(.system(size: 10))
                        .foregroundColor(.white.opacity(0.42))
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                } else {
                    ScrollView(.vertical, showsIndicators: false) {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(state.notificationHistory.prefix(4)) { item in
                                VStack(alignment: .leading, spacing: 1) {
                                    Text("\(item.appName): \(item.title)")
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundColor(.white)
                                        .lineLimit(1)
                                    if !item.body.isEmpty {
                                        Text(item.body)
                                            .font(.system(size: 9.5))
                                            .foregroundColor(.white.opacity(0.55))
                                            .lineLimit(1)
                                    }
                                }
                                .padding(.vertical, 2)
                            }
                        }
                    }
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(RoundedRectangle(cornerRadius: 14).fill(Color.white.opacity(0.08)))
        }
    }

    // MARK: - Settings Tab

    private var settingsTabView: some View {
        VStack(spacing: 8) {
            HStack {
                VStack(alignment: .leading, spacing: 1.5) {
                    Text("Bildirishnomalar (Telegram, Chrome...)")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(.white)
                    Text(state.notificationsTrusted ? "Faol — barcha ilovalar kuzatilmoqda" : "Accessibility ruxsati kerak")
                        .font(.system(size: 9.5))
                        .foregroundColor(state.notificationsTrusted ? .green : .orange)
                }
                Spacer()
                if state.notificationsTrusted {
                    Button("Test") {
                        state.setExpanded(false)
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                            state.triggerTestNotification()
                        }
                    }
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundColor(.black)
                    .padding(.horizontal, 10).padding(.vertical, 4)
                    .background(Capsule().fill(Color.green))
                    .buttonStyle(.plain)
                } else {
                    Button("Ruxsat berish") {
                        state.requestNotificationPermission()
                    }
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundColor(.black)
                    .padding(.horizontal, 10).padding(.vertical, 4)
                    .background(Capsule().fill(Color.orange))
                    .buttonStyle(.plain)
                }
            }

            Divider().background(Color.white.opacity(0.12))

            HStack {
                VStack(alignment: .leading, spacing: 1.5) {
                    Text("Yopiq notch'da jonli Lyrics satri")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(.white)
                    Text("Qo‘shiq so‘zlari tepada ko‘rinib turadi")
                        .font(.system(size: 9.5))
                        .foregroundColor(.white.opacity(0.55))
                }
                Spacer()
                Toggle("", isOn: $state.compactLyricsTicker)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.mini)
            }

            HStack(spacing: 8) {
                Button("⚡ Zaryad testi") {
                    state.isPinnedOpen = false
                    state.setExpanded(false)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                        state.triggerPowerFlash()
                    }
                }
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundColor(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.12)))
                .buttonStyle(.plain)

                Button("🔔 Xabar testi") {
                    state.isPinnedOpen = false
                    state.setExpanded(false)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                        state.triggerTestNotification()
                    }
                }
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundColor(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.12)))
                .buttonStyle(.plain)
            }
        }
        .padding(11)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 16).fill(Color.white.opacity(0.08)))
    }

    private func statBar(label: String, value: String, fraction: Double, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(label).font(.system(size: 9.5, weight: .semibold)).foregroundColor(.white.opacity(0.6))
                Spacer()
                Text(value).font(.system(size: 9.5, weight: .bold, design: .monospaced)).foregroundColor(.white)
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.12))
                    Capsule().fill(color).frame(width: max(3, geo.size.width * min(1, max(0, fraction))))
                }
            }
            .frame(height: 5)
        }
    }

    private var batteryColor: Color {
        if state.power.isPluggedIn { return .green }
        if state.power.percent <= 20 { return .red }
        return .white
    }
}
