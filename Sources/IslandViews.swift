import AppKit
import SwiftUI

struct IslandRootView: View {
    @ObservedObject var state: IslandState

    var body: some View {
        let size = state.currentSize
        let isBanner = !state.isExpanded && state.activeNotification != nil
        let shape = DynamicIslandShape(
            topRadius: state.isExpanded ? 12 : (isBanner ? 10 : 6),
            bottomRadius: state.isExpanded ? 24 : (isBanner ? 20 : 10)
        )

        ZStack(alignment: .top) {
            // Pure OLED matte black shell — ZERO neon glow, ZERO border outline
            shape
                .fill(Color.black)
                .shadow(
                    color: Color.black.opacity(state.isExpanded ? 0.48 : (isBanner ? 0.36 : 0.0)),
                    radius: state.isExpanded ? 20 : 12,
                    x: 0,
                    y: state.isExpanded ? 10 : 6
                )

            // Fixed-width inner layers clipped to the morphing shape so content NEVER squishes or jumps
            ZStack(alignment: .top) {
                if state.isExpanded {
                    expandedBody
                        .frame(width: IslandState.expandedWidth - 44, alignment: .top)
                        .padding(.top, state.notchHeight + 4)
                        .padding(.bottom, 14)
                        .transition(.opacity)
                } else if let banner = state.activeNotification {
                    notificationBannerView(banner)
                        .frame(width: 318, alignment: .leading)
                        .padding(.top, state.notchHeight - 4)
                        .padding(.bottom, 8)
                        .transition(.opacity)
                } else {
                    compactWingsView
                        .frame(width: max(state.notchWidth, size.width) - 24, height: state.notchHeight)
                        .transition(.opacity)
                }
            }
            .frame(width: size.width, height: size.height, alignment: .top)
            .clipShape(shape)
        }
        .frame(width: size.width, height: size.height, alignment: .top)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    // MARK: - Compact Wings (Closed Notch)

    private var compactWingsView: some View {
        HStack(spacing: 8) {
            if state.showingPowerBanner {
                Image(systemName: state.power.isPluggedIn ? "bolt.fill" : "battery.50")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(state.power.isPluggedIn ? .green : .orange)
                Spacer(minLength: state.notchWidth - 10)
                Text("\(state.power.percent)%")
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundColor(state.power.isPluggedIn ? .green : .orange)
            } else if state.showingTimerDone {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.green)
                Spacer(minLength: state.notchWidth - 10)
                Text("Done")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.green)
            } else if state.timerRunning {
                Image(systemName: "timer")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(.orange)
                Spacer(minLength: state.notchWidth - 10)
                Text(state.timerFormatted())
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundColor(.orange)
            } else if state.track.isPlaying {
                if let art = state.artwork {
                    Image(nsImage: art)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: 17, height: 17)
                        .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                } else {
                    Image(systemName: "music.note")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundColor(.white.opacity(0.9))
                }

                Spacer(minLength: state.notchWidth - 8)

                if state.compactLyricsTicker, let line = state.currentLyricText, !line.isEmpty {
                    Text(line)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(.white.opacity(0.9))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                AudioWaveView(active: true, tint: state.accentColor)
            } else if state.power.percent <= 20 && !state.power.isPluggedIn {
                Image(systemName: "battery.25")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.red)
                Spacer(minLength: state.notchWidth - 10)
                Text("\(state.power.percent)%")
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundColor(.red)
            } else {
                Spacer()
            }
        }
    }

    // MARK: - Live Notification Banner

    private func notificationBannerView(_ banner: NotificationBanner) -> some View {
        HStack(spacing: 10) {
            if let icon = state.activeNotificationIcon {
                Image(nsImage: icon)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 30, height: 30)
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color.white.opacity(0.14))
                        .frame(width: 30, height: 30)
                    Image(systemName: "bell.badge.fill")
                        .font(.system(size: 13))
                        .foregroundColor(.white)
                }
            }

            VStack(alignment: .leading, spacing: 1.5) {
                HStack(spacing: 5) {
                    Text(banner.title.isEmpty ? banner.appName : banner.title)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(.white)
                        .lineLimit(1)
                    if !banner.appName.isEmpty && banner.appName != banner.title {
                        Text(banner.appName)
                            .font(.system(size: 10.5, weight: .regular))
                            .foregroundColor(.white.opacity(0.48))
                            .lineLimit(1)
                    }
                }
                if !banner.body.isEmpty || !banner.subtitle.isEmpty {
                    Text(banner.body.isEmpty ? banner.subtitle : banner.body)
                        .font(.system(size: 11, weight: .regular))
                        .foregroundColor(.white.opacity(0.78))
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Button {
                state.dismissNotification()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundColor(.white.opacity(0.6))
                    .frame(width: 20, height: 20)
                    .background(Circle().fill(Color.white.opacity(0.12)))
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
        .frame(maxWidth: .infinity, alignment: .top)
    }

    private var headerBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 4) {
                ForEach(IslandTab.allCases, id: \.self) { tab in
                    Button {
                        state.selectTab(tab)
                    } label: {
                        Image(systemName: tab.icon)
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundColor(state.selectedTab == tab ? .black : .white.opacity(0.65))
                            .frame(width: 26, height: 22)
                            .background(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(state.selectedTab == tab ? Color.white : Color.white.opacity(0.10))
                            )
                    }
                    .buttonStyle(.plain)
                    .help(tab.rawValue)
                }
            }

            Spacer()

            HStack(spacing: 7) {
                Button {
                    state.isPinnedOpen.toggle()
                } label: {
                    Image(systemName: state.isPinnedOpen ? "pin.fill" : "pin")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(state.isPinnedOpen ? .black : .white.opacity(0.6))
                        .frame(width: 22, height: 20)
                        .background(Capsule().fill(state.isPinnedOpen ? Color.white : Color.white.opacity(0.10)))
                }
                .buttonStyle(.plain)
                .help(state.isPinnedOpen ? "Unpin Island" : "Pin Open")

                Text(state.clockText)
                    .font(.system(size: 12, weight: .semibold).monospacedDigit())
                    .foregroundColor(.white)

                HStack(spacing: 3) {
                    Image(systemName: state.power.isPluggedIn ? "bolt.fill" : "battery.75")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(batteryColor)
                    Text("\(state.power.percent)%")
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .foregroundColor(.white.opacity(0.9))
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 2.5)
                .background(Capsule().fill(Color.white.opacity(0.10)))
            }
        }
    }

    // MARK: - Music + 4-Source Synced Lyrics Tab

    private var musicTabView: some View {
        VStack(spacing: 10) {
            VStack(spacing: 9) {
                HStack(spacing: 12) {
                    // Artwork (clean continuous corners, zero neon halo)
                    ZStack {
                        if let art = state.artwork {
                            Image(nsImage: art)
                                .resizable()
                                .aspectRatio(contentMode: .fill)
                                .frame(width: 52, height: 52)
                                .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                        } else {
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .fill(Color.white.opacity(0.10))
                                .frame(width: 52, height: 52)
                            Image(systemName: "music.note")
                                .font(.system(size: 19, weight: .medium))
                                .foregroundColor(.white.opacity(0.75))
                        }
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Text(state.track.isAvailable ? state.track.title : "Not Playing")
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundColor(.white)
                            .lineLimit(1)

                        Text(state.track.isAvailable
                             ? (state.track.artist.isEmpty ? state.track.appName : state.track.artist)
                             : "Yandex Music, YouTube, Spotify, Apple Music")
                            .font(.system(size: 11.5, weight: .regular))
                            .foregroundColor(.white.opacity(0.60))
                            .lineLimit(1)

                        if state.track.isAvailable && !state.track.appName.isEmpty {
                            HStack(spacing: 4) {
                                Circle()
                                    .fill(state.track.isPlaying ? Color.green : Color.white.opacity(0.35))
                                    .frame(width: 5, height: 5)
                                Text(state.track.appName)
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundColor(.white.opacity(0.45))
                                    .lineLimit(1)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    // Dedicated Lyrics toggle button next to track
                    Button {
                        state.toggleLyricsDrawer()
                    } label: {
                        VStack(spacing: 2) {
                            if case .loading = state.lyricsState {
                                ProgressView()
                                    .controlSize(.mini)
                                    .tint(state.showLyricsDrawer ? .black : .white)
                                    .frame(width: 14, height: 14)
                            } else {
                                Image(systemName: "quote.bubble.fill")
                                    .font(.system(size: 13, weight: .semibold))
                            }
                            Text("Lyrics")
                                .font(.system(size: 9, weight: .semibold))
                        }
                        .foregroundColor(state.showLyricsDrawer ? .black : .white.opacity(0.9))
                        .frame(width: 46, height: 42)
                        .background(
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .fill(state.showLyricsDrawer ? Color.white : Color.white.opacity(0.12))
                        )
                    }
                    .buttonStyle(.plain)
                    .help("Show Synced Lyrics (LRCLIB, Musixmatch, NetEase, Kugou)")
                }

                // Scrubber + elapsed/duration
                HStack(spacing: 8) {
                    Text(formatDuration(state.liveElapsed))
                        .font(.system(size: 10, weight: .medium).monospacedDigit())
                        .foregroundColor(.white.opacity(0.52))
                        .frame(width: 32, alignment: .leading)

                    TrackScrubber(
                        elapsed: state.liveElapsed,
                        duration: state.track.duration
                    ) { targetSec in
                        state.seek(to: targetSec)
                    }

                    Text(formatDuration(state.track.duration))
                        .font(.system(size: 10, weight: .medium).monospacedDigit())
                        .foregroundColor(.white.opacity(0.52))
                        .frame(width: 32, alignment: .trailing)
                }

                // Transport buttons
                HStack(spacing: 28) {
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
            .background(RoundedRectangle(cornerRadius: 15, style: .continuous).fill(Color.white.opacity(0.08)))

            if state.showLyricsDrawer {
                lyricsDrawerView
            }
        }
    }

    private var lyricsDrawerView: some View {
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                switch state.lyricsState {
                case .loaded(let bundle):
                    HStack(spacing: 4) {
                        Circle()
                            .fill(bundle.isSynced ? Color.green : Color.orange)
                            .frame(width: 5.5, height: 5.5)
                        Text(bundle.source.rawValue)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundColor(.white.opacity(0.85))
                        Text(bundle.isSynced ? "Synced" : "Plain")
                            .font(.system(size: 9.5, weight: .regular))
                            .foregroundColor(.white.opacity(0.45))
                    }
                case .loading:
                    Text("Searching 4 lyrics databases...")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundColor(.white.opacity(0.65))
                case .notFound:
                    Text("No lyrics found")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundColor(.white.opacity(0.55))
                case .idle:
                    Text("Lyrics")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundColor(.white.opacity(0.5))
                }

                Spacer()

                if case .loaded(let bundle) = state.lyricsState, bundle.isSynced {
                    HStack(spacing: 4) {
                        Button { state.adjustLyricsOffset(-1.0) } label: {
                            Text("-1s")
                                .font(.system(size: 9.5, weight: .semibold).monospacedDigit())
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(Capsule().fill(Color.white.opacity(0.11)))
                        }
                        Button { state.resetLyricsOffset() } label: {
                            Text(String(format: "%+.0fs", state.lyricsOffsetSeconds))
                                .font(.system(size: 9.5, weight: .semibold).monospacedDigit())
                                .foregroundColor(state.lyricsOffsetSeconds == 0 ? .white.opacity(0.5) : .white)
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(Capsule().fill(Color.white.opacity(0.07)))
                        }
                        Button { state.adjustLyricsOffset(1.0) } label: {
                            Text("+1s")
                                .font(.system(size: 9.5, weight: .semibold).monospacedDigit())
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(Capsule().fill(Color.white.opacity(0.11)))
                        }
                    }
                    .foregroundColor(.white.opacity(0.85))
                    .buttonStyle(.plain)
                    .help("Adjust sync offset for music video intros")
                }

                Button {
                    state.fetchLyricsForCurrentTrack()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(.white.opacity(0.6))
                        .frame(width: 20, height: 18)
                }
                .buttonStyle(.plain)
                .help("Retry lyrics search")
            }

            Group {
                switch state.lyricsState {
                case .idle:
                    Text("Play any song to view live synced lyrics.")
                        .font(.system(size: 11.5))
                        .foregroundColor(.white.opacity(0.45))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                case .loading:
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small).tint(.white)
                        Text("Checking LRCLIB, Musixmatch, NetEase, Kugou...")
                            .font(.system(size: 11))
                            .foregroundColor(.white.opacity(0.65))
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                case .notFound:
                    Text("Lyrics not found across LRCLIB, Musixmatch, NetEase, or Kugou.")
                        .font(.system(size: 11))
                        .foregroundColor(.white.opacity(0.5))
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                case .loaded(let bundle):
                    ScrollViewReader { proxy in
                        ScrollView(.vertical, showsIndicators: false) {
                            LazyVStack(alignment: .leading, spacing: 6) {
                                ForEach(bundle.lines) { line in
                                    let isActive = bundle.isSynced && (line.id == state.activeLyricIndex)
                                    let isPast = bundle.isSynced && (line.id < state.activeLyricIndex)
                                    Text(line.text)
                                        .font(.system(size: isActive ? 13.5 : 11.5, weight: isActive ? .semibold : .regular))
                                        .foregroundColor(
                                            isActive
                                                ? .white
                                                : (isPast ? .white.opacity(0.32) : .white.opacity(0.52))
                                        )
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(.vertical, isActive ? 1.5 : 0)
                                        .id(line.id)
                                        .contentShape(Rectangle())
                                        .onTapGesture {
                                            if bundle.isSynced && line.time >= 0 {
                                                state.seek(to: max(0, line.time + state.lyricsOffsetSeconds))
                                            }
                                        }
                                }
                            }
                            .padding(.vertical, 16)
                        }
                        // Apple Music-style soft vertical fade so bottom/top lines never clip harshly
                        .mask(
                            LinearGradient(
                                stops: [
                                    .init(color: .clear, location: 0.0),
                                    .init(color: .black, location: 0.14),
                                    .init(color: .black, location: 0.86),
                                    .init(color: .clear, location: 1.0)
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                        .onChange(of: state.activeLyricIndex) { _, newIdx in
                            if newIdx >= 0 {
                                withAnimation(.easeInOut(duration: 0.28)) {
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
            .frame(height: 118)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 15, style: .continuous).fill(Color.white.opacity(0.07)))
    }

    // MARK: - Timer Tab

    private var timerTabView: some View {
        HStack(spacing: 14) {
            VStack(spacing: 6) {
                Text(state.timerTotal > 0 ? state.timerFormatted() : "00:00")
                    .font(.system(size: 28, weight: .semibold).monospacedDigit())
                    .foregroundColor(state.timerRunning ? .orange : .white)

                HStack(spacing: 10) {
                    Button { state.toggleTimer() } label: {
                        Image(systemName: state.timerRunning ? "pause.fill" : "play.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(.black)
                            .frame(width: 36, height: 24)
                            .background(Capsule().fill(state.timerTotal > 0 ? Color.orange : Color.white.opacity(0.25)))
                    }
                    .buttonStyle(.plain)

                    Button { state.resetTimer() } label: {
                        Image(systemName: "arrow.counterclockwise")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(.white.opacity(0.85))
                            .frame(width: 34, height: 24)
                            .background(Capsule().fill(Color.white.opacity(0.14)))
                    }
                    .buttonStyle(.plain)
                }
            }
            .frame(width: 132)

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                ForEach([1, 5, 15, 25], id: \.self) { mins in
                    Button {
                        state.startTimer(minutes: mins)
                    } label: {
                        Text("\(mins) min")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 11)
                            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(0.12)))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 15, style: .continuous).fill(Color.white.opacity(0.08)))
    }

    // MARK: - System & Recent Alerts Tab

    private var systemTabView: some View {
        HStack(spacing: 10) {
            VStack(spacing: 8) {
                statBar(label: "CPU", value: String(format: "%.1f%%", state.stats.cpuPercent), fraction: state.stats.cpuPercent / 100.0, color: .white.opacity(0.9))
                statBar(label: "Memory", value: String(format: "%.1f / %.0f GB", state.stats.ramUsedGB, state.stats.ramTotalGB), fraction: state.stats.ramUsedGB / max(1, state.stats.ramTotalGB), color: .white.opacity(0.75))
                HStack(spacing: 6) {
                    Text(String(format: "%.0f GB free", state.stats.diskFreeGB))
                        .font(.system(size: 10, weight: .medium).monospacedDigit())
                        .foregroundColor(.white.opacity(0.72))
                    Spacer()
                    Text("Up \(state.stats.uptimeText)")
                        .font(.system(size: 10, weight: .regular).monospacedDigit())
                        .foregroundColor(.white.opacity(0.5))
                }
            }
            .padding(11)
            .frame(width: 174)
            .frame(maxHeight: .infinity)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.08)))

            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Image(systemName: "bell.fill").font(.system(size: 9.5)).foregroundColor(.white.opacity(0.7))
                    Text("Recent Alerts").font(.system(size: 10.5, weight: .semibold)).foregroundColor(.white.opacity(0.8))
                    Spacer()
                }
                if state.notificationHistory.isEmpty {
                    Text(state.notificationsTrusted ? "No alerts yet" : "Grant Accessibility in Settings")
                        .font(.system(size: 10.5))
                        .foregroundColor(.white.opacity(0.45))
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                } else {
                    ScrollView(.vertical, showsIndicators: false) {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(state.notificationHistory.prefix(4)) { item in
                                Button {
                                    state.openNotification(item)
                                } label: {
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text("\(item.appName) · \(item.title)")
                                            .font(.system(size: 10.5, weight: .semibold))
                                            .foregroundColor(.white)
                                            .lineLimit(1)
                                        if !item.body.isEmpty {
                                            Text(item.body)
                                                .font(.system(size: 10))
                                                .foregroundColor(.white.opacity(0.55))
                                                .lineLimit(1)
                                        }
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.vertical, 2)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
            .padding(11)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.08)))
        }
    }

    // MARK: - Settings Tab

    private var settingsTabView: some View {
        VStack(spacing: 8) {
            HStack {
                VStack(alignment: .leading, spacing: 1.5) {
                    Text("App Notifications")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundColor(.white)
                    Text(state.notificationsTrusted
                         ? "Active · Watching NotificationCenter (PID \(state.notificationCenterPid))"
                         : "Requires Accessibility permission for Telegram, Chrome & all apps")
                        .font(.system(size: 10))
                        .foregroundColor(state.notificationsTrusted ? .green : .orange)
                        .lineLimit(1)
                }
                Spacer()
                if state.notificationsTrusted {
                    Button("Real Test") {
                        state.isPinnedOpen = false
                        state.setExpanded(false)
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                            state.triggerRealSystemNotification()
                        }
                    }
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundColor(.black)
                    .padding(.horizontal, 10).padding(.vertical, 4)
                    .background(Capsule().fill(Color.green))
                    .buttonStyle(.plain)
                } else {
                    Button("Enable") {
                        state.requestNotificationPermission()
                    }
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundColor(.black)
                    .padding(.horizontal, 10).padding(.vertical, 4)
                    .background(Capsule().fill(Color.white))
                    .buttonStyle(.plain)
                }
            }

            Divider().background(Color.white.opacity(0.12))

            HStack {
                VStack(alignment: .leading, spacing: 1.5) {
                    Text("Live Lyrics in Compact Notch")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundColor(.white)
                    Text("Display current lyric line when collapsed")
                        .font(.system(size: 10))
                        .foregroundColor(.white.opacity(0.55))
                }
                Spacer()
                Toggle("", isOn: $state.compactLyricsTicker)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.mini)
            }

            HStack(spacing: 8) {
                Button("Test Charge") {
                    state.isPinnedOpen = false
                    state.setExpanded(false)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                        state.triggerPowerFlash()
                    }
                }
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 5.5)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(0.12)))
                .buttonStyle(.plain)

                Button("Preview Alert") {
                    state.isPinnedOpen = false
                    state.setExpanded(false)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                        state.triggerSimulatedNotification()
                    }
                }
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 5.5)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(0.12)))
                .buttonStyle(.plain)
            }
        }
        .padding(11)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 15, style: .continuous).fill(Color.white.opacity(0.08)))
    }

    private func statBar(label: String, value: String, fraction: Double, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(label).font(.system(size: 10, weight: .medium)).foregroundColor(.white.opacity(0.6))
                Spacer()
                Text(value).font(.system(size: 10, weight: .semibold).monospacedDigit()).foregroundColor(.white)
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.12))
                    Capsule().fill(color).frame(width: max(3, geo.size.width * min(1, max(0, fraction))))
                }
            }
            .frame(height: 4.5)
        }
    }

    private var batteryColor: Color {
        if state.power.isPluggedIn { return .green }
        if state.power.percent <= 20 { return .red }
        return .white
    }
}
