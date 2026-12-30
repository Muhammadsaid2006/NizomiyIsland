import AppKit
import SwiftUI

private struct IslandMorphKey: Equatable {
    let width: CGFloat
    let height: CGFloat
    let topRadius: CGFloat
    let bottomRadius: CGFloat
    let isExpanded: Bool
    let isTallCard: Bool
    let isLyricsStrip: Bool
}

struct IslandRootView: View {
    @ObservedObject var state: IslandState

    var body: some View {
        let size = state.currentSize
        let tallCard = state.isShowingTallCard
        let lyricsStrip = state.isShowingCompactLyricsStrip
        let topR: CGFloat = state.isExpanded ? 13 : (tallCard ? 10 : (lyricsStrip ? 9 : 6))
        let bottomR: CGFloat = state.isExpanded ? 26 : (tallCard ? 21 : (lyricsStrip ? 16 : 10))
        let shape = DynamicIslandShape(topRadius: topR, bottomRadius: bottomR)
        let morphKey = IslandMorphKey(
            width: size.width,
            height: size.height,
            topRadius: topR,
            bottomRadius: bottomR,
            isExpanded: state.isExpanded,
            isTallCard: tallCard,
            isLyricsStrip: lyricsStrip
        )
        let anim = state.activeMorphAnimation

        ZStack(alignment: .top) {
            // Pure Apple OLED matte black shell — zero neon glow, zero colored border
            shape
                .fill(Color.black)
                .shadow(
                    color: Color.black.opacity(state.isExpanded ? 0.48 : (tallCard ? 0.36 : (lyricsStrip ? 0.24 : 0.0))),
                    radius: state.isExpanded ? 22 : (tallCard ? 12 : 8),
                    x: 0,
                    y: state.isExpanded ? 11 : 6
                )

            // Fixed-width content layers cleanly masked inside the liquid morphing shape
            ZStack(alignment: .top) {
                if state.isExpanded {
                    expandedBody
                        .frame(width: IslandState.expandedWidth - 44, alignment: .top)
                        .padding(.top, state.notchHeight + 4)
                        .padding(.bottom, 22)
                        .transition(.liquidReveal)
                } else if let banner = state.activeNotification {
                    notificationBannerView(banner)
                        .frame(width: 322, alignment: .leading)
                        .padding(.top, state.notchHeight - 2)
                        .padding(.bottom, 14)
                        .transition(.liquidReveal)
                } else if let hud = state.activeHUD {
                    transientHUDView(hud)
                        .transition(tallCard ? .liquidReveal : .liquidPill)
                } else {
                    compactIdleWingsView(totalWidth: size.width)
                        .transition(lyricsStrip ? .liquidReveal : .liquidPill)
                }
            }
            .frame(width: size.width, height: size.height, alignment: .top)
            .clipShape(shape)
        }
        .frame(width: size.width, height: size.height, alignment: .top)
        .animation(anim, value: morphKey)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    // MARK: - Mathematically Notch-Safe Symmetric Wing Row
    // Keeps an exact centered dead-zone (notchWidth + 16pt) over the physical MacBook camera notch
    // so NO icon, bar, percentage, or lyric ever goes behind the camera.

    private func notchWingRow<Left: View, Right: View>(
        wingWidth: CGFloat,
        @ViewBuilder left: () -> Left,
        @ViewBuilder right: () -> Right
    ) -> some View {
        HStack(spacing: 0) {
            left()
                .frame(width: wingWidth, alignment: .leading)
            Color.clear
                .frame(width: state.notchDeadZone)
            right()
                .frame(width: wingWidth, alignment: .trailing)
        }
        .frame(width: state.notchDeadZone + wingWidth * 2, height: state.notchHeight)
    }

    // MARK: - Transient Hardware / System Action HUDs

    @ViewBuilder
    private func transientHUDView(_ hud: TransientHUD) -> some View {
        switch hud {
        case .trackChanged(let peek):
            trackSneakPeekView(peek)
                .frame(width: 318, alignment: .leading)
                .padding(.top, state.notchHeight - 2)
                .padding(.bottom, 14)
                .contentShape(Rectangle())
                .onTapGesture { state.handleHUDTap() }

        case .bluetooth(let dev):
            bluetoothCardView(dev)
                .frame(width: 294, alignment: .leading)
                .padding(.top, state.notchHeight - 2)
                .padding(.bottom, 14)

        case .audioRoute(let name, let category):
            HStack(spacing: 10) {
                Image(systemName: category.symbolName)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(.white)
                    .frame(width: 28, height: 28)
                    .background(Circle().fill(Color.white.opacity(0.14)))
                VStack(alignment: .leading, spacing: 1) {
                    Text(state.tr(.audioOutput))
                        .font(.system(size: 10, weight: .medium))
                        .foregroundColor(.white.opacity(0.5))
                    Text(name)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(.white)
                        .lineLimit(1)
                }
                Spacer()
            }
            .frame(width: 264, alignment: .leading)
            .padding(.top, state.notchHeight - 4)
            .padding(.bottom, 14)

        case .drive(let info):
            HStack(spacing: 10) {
                Image(systemName: info.mounted ? "externaldrive.fill.badge.checkmark" : "eject.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(info.mounted ? .green : .orange)
                    .frame(width: 28, height: 28)
                    .background(Circle().fill(Color.white.opacity(0.12)))
                VStack(alignment: .leading, spacing: 1) {
                    Text(info.mounted ? state.tr(.driveConnected) : state.tr(.driveEjected))
                        .font(.system(size: 10, weight: .medium))
                        .foregroundColor(.white.opacity(0.52))
                    Text(info.name)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(.white)
                        .lineLimit(1)
                }
                Spacer()
                if info.mounted {
                    Text(state.tr(.openBtn))
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundColor(.black)
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(Capsule().fill(Color.white))
                }
            }
            .frame(width: 290, alignment: .leading)
            .padding(.top, state.notchHeight - 4)
            .padding(.bottom, 14)
            .contentShape(Rectangle())
            .onTapGesture { state.handleHUDTap() }

        case .download(let info):
            HStack(spacing: 10) {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(.green)
                    .frame(width: 28, height: 28)
                    .background(Circle().fill(Color.green.opacity(0.18)))
                VStack(alignment: .leading, spacing: 1) {
                    Text(state.tr(.downloadComplete))
                        .font(.system(size: 10, weight: .medium))
                        .foregroundColor(.white.opacity(0.52))
                    Text(info.fileName)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundColor(.white)
                        .lineLimit(1)
                }
                Spacer()
                Text(state.tr(.revealBtn))
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundColor(.black)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Capsule().fill(Color.white))
            }
            .frame(width: 290, alignment: .leading)
            .padding(.top, state.notchHeight - 4)
            .padding(.bottom, 14)
            .contentShape(Rectangle())
            .onTapGesture { state.handleHUDTap() }

        case .volume(let info):
            notchWingRow(wingWidth: 76) {
                HStack(spacing: 5) {
                    Image(systemName: volumeIcon(level: info.level, muted: info.isMuted))
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundColor(info.isMuted ? .red : .white)
                        .frame(width: 15, alignment: .center)
                    Text(info.isMuted ? state.tr(.muteLabel) : "\(Int(round(info.level * 100)))%")
                        .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                        .foregroundColor(info.isMuted ? .red : .white.opacity(0.92))
                        .lineLimit(1)
                }
            } right: {
                slimLevelBar(value: info.isMuted ? 0 : info.level, tint: info.isMuted ? .red : .white, width: 66)
            }

        case .brightness(let info):
            notchWingRow(wingWidth: 76) {
                HStack(spacing: 5) {
                    Image(systemName: "sun.max.fill")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundColor(.yellow)
                        .frame(width: 15, alignment: .center)
                    Text("\(Int(round(info.level * 100)))%")
                        .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                        .foregroundColor(.white.opacity(0.92))
                        .lineLimit(1)
                }
            } right: {
                slimLevelBar(value: info.level, tint: .white, width: 66)
            }

        case .power(let pluggedIn, let percent):
            notchWingRow(wingWidth: 54) {
                Image(systemName: pluggedIn ? "bolt.fill" : "battery.50")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundColor(pluggedIn ? .green : .orange)
            } right: {
                Text("\(percent)%")
                    .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                    .foregroundColor(pluggedIn ? .green : .orange)
            }

        case .capsLock(let enabled):
            notchWingRow(wingWidth: 54) {
                Image(systemName: enabled ? "capslock.fill" : "capslock")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(enabled ? .white : .white.opacity(0.55))
            } right: {
                Text(enabled ? state.tr(.capsOn) : state.tr(.capsOff))
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundColor(enabled ? .white : .white.opacity(0.55))
            }

        case .timerDone:
            notchWingRow(wingWidth: 60) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundColor(.green)
            } right: {
                Text(state.tr(.timerDone))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.green)
                    .lineLimit(1)
            }
        }
    }

    private func trackSneakPeekView(_ peek: TrackSneakPeek) -> some View {
        let liveArt = state.artworkFor(bundleId: peek.bundleId) ?? state.artwork
        let liveTint = state.accentFor(bundleId: peek.bundleId)
        let subLine: String = {
            if !peek.artist.isEmpty && !peek.appName.isEmpty {
                return "\(peek.artist) · \(peek.appName)"
            }
            return peek.artist.isEmpty ? peek.appName : peek.artist
        }()

        return HStack(spacing: 11) {
            ZStack {
                if let art = liveArt {
                    Image(nsImage: art)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: 36, height: 36)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                } else if let icon = state.appIcon(for: peek.bundleId) {
                    Image(nsImage: icon)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 34, height: 34)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                } else {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.white.opacity(0.14))
                        .frame(width: 36, height: 36)
                    Image(systemName: "music.note")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(.white)
                }
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(peek.title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundColor(.white)
                    .lineLimit(1)
                if !subLine.isEmpty {
                    Text(subLine)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundColor(.white.opacity(0.60))
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            AudioWaveView(active: true, tint: liveTint)
                .padding(.trailing, 2)
        }
    }

    private func bluetoothCardView(_ dev: BluetoothDeviceAlert) -> some View {
        HStack(spacing: 11) {
            ZStack {
                Circle()
                    .fill(dev.connected ? Color.green.opacity(0.18) : Color.white.opacity(0.12))
                    .frame(width: 32, height: 32)
                Image(systemName: dev.category.symbolName)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(dev.connected ? .white : .white.opacity(0.55))
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(dev.name)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(.white)
                    .lineLimit(1)
                Text(dev.connected ? state.tr(.connected) : state.tr(.disconnected))
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundColor(dev.connected ? .green : .white.opacity(0.5))
            }

            Spacer()

            if dev.connected {
                if let l = dev.batteryLeft, let r = dev.batteryRight {
                    HStack(spacing: 6) {
                        miniBatteryPill(label: "L", pct: l)
                        miniBatteryPill(label: "R", pct: r)
                        if let c = dev.batteryCase {
                            miniBatteryPill(label: "C", pct: c)
                        }
                    }
                } else if let m = dev.batteryMain ?? dev.batteryLeft ?? dev.batteryRight {
                    miniBatteryPill(label: nil, pct: m)
                }
            }
        }
    }

    private func miniBatteryPill(label: String?, pct: Int) -> some View {
        let color: Color = pct <= 20 ? .red : (pct <= 40 ? .orange : .green)
        return HStack(spacing: 2.5) {
            if let l = label {
                Text(l)
                    .font(.system(size: 9, weight: .bold))
                    .foregroundColor(.white.opacity(0.55))
            }
            Text("\(pct)%")
                .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                .foregroundColor(color)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(Capsule().fill(Color.white.opacity(0.10)))
    }

    private func slimLevelBar(value: Double, tint: Color, width: CGFloat = 66) -> some View {
        ZStack(alignment: .leading) {
            Capsule().fill(Color.white.opacity(0.20)).frame(width: width, height: 4.5)
            Capsule().fill(tint).frame(width: max(3, width * min(1, max(0, value))), height: 4.5)
        }
    }

    private func volumeIcon(level: Double, muted: Bool) -> String {
        if muted || level <= 0.01 { return "speaker.slash.fill" }
        if level < 0.35 { return "speaker.wave.1.fill" }
        if level < 0.70 { return "speaker.wave.2.fill" }
        return "speaker.wave.3.fill"
    }

    // MARK: - Compact Idle / Playing / Under-Notch Lyrics / Timer Wings

    @ViewBuilder
    private func compactIdleWingsView(totalWidth: CGFloat) -> some View {
        if state.timerRunning {
            notchWingRow(wingWidth: 54) {
                Image(systemName: "timer")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(.orange)
            } right: {
                Text(state.timerFormatted())
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundColor(.orange)
            }
        } else if state.track.isPlaying {
            if state.compactLyricsTicker, let line = state.currentLyricText, !line.isEmpty {
                // Dedicated clean strip strictly BELOW the physical camera notch (zero occlusion!)
                let topWingW = max(36, (totalWidth - state.notchDeadZone - 28) / 2)
                VStack(spacing: 0) {
                    notchWingRow(wingWidth: topWingW) {
                        compactArtworkTile
                    } right: {
                        HStack(spacing: 5) {
                            if state.activePlayingCount > 1 {
                                multiCountBadge
                            }
                            AudioWaveView(active: true, tint: state.accentColor)
                        }
                    }

                    Text(line)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundColor(.white.opacity(0.92))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(width: max(200, totalWidth - 34), height: 20, alignment: .center)
                        .padding(.bottom, 6)
                }
            } else {
                let wingW: CGFloat = state.activePlayingCount > 1 ? 58 : 48
                notchWingRow(wingWidth: wingW) {
                    compactArtworkTile
                } right: {
                    HStack(spacing: 5) {
                        if state.activePlayingCount > 1 {
                            multiCountBadge
                        }
                        AudioWaveView(active: true, tint: state.accentColor)
                    }
                }
            }
        } else if state.power.percent <= 20 && !state.power.isPluggedIn {
            notchWingRow(wingWidth: 54) {
                Image(systemName: "battery.25")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.red)
            } right: {
                Text("\(state.power.percent)%")
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundColor(.red)
            }
        } else {
            Color.clear.frame(width: state.notchWidth, height: state.notchHeight)
        }
    }

    @ViewBuilder
    private var compactArtworkTile: some View {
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
    }

    private var multiCountBadge: some View {
        Text("\(state.activePlayingCount)")
            .font(.system(size: 9, weight: .bold).monospacedDigit())
            .foregroundColor(.black)
            .padding(.horizontal, 4.5)
            .padding(.vertical, 1)
            .background(Capsule().fill(Color.white.opacity(0.88)))
    }

    // MARK: - Live Universal Notification Banner

    private func notificationBannerView(_ banner: NotificationBanner) -> some View {
        let bodyText = state.displayNotificationBody(banner)
        return HStack(spacing: 10) {
            if let icon = state.activeNotificationIcon {
                Image(nsImage: icon)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 32, height: 32)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.white.opacity(0.14))
                        .frame(width: 32, height: 32)
                    Image(systemName: "bell.badge.fill")
                        .font(.system(size: 14))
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
                            .font(.system(size: 10.5))
                            .foregroundColor(.white.opacity(0.45))
                            .lineLimit(1)
                    }
                    if banner.isMutedByFocus {
                        Image(systemName: "moon.fill")
                            .font(.system(size: 9))
                            .foregroundColor(.indigo)
                    }
                }
                if !bodyText.isEmpty {
                    Text(bodyText)
                        .font(.system(size: 11))
                        .foregroundColor(.white.opacity(0.76))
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
        .onTapGesture { state.openActiveNotification() }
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
                    .help(state.tabTitle(tab))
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
                .help(state.isPinnedOpen ? state.tr(.unpin) : state.tr(.pinOpen))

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

    // MARK: - Music + Multi-Player Switcher + 4-Source Lyrics Tab

    private var musicTabView: some View {
        VStack(spacing: 8) {
            if state.players.count > 1 {
                multiPlayerSwitcherBar
            }

            VStack(spacing: 9) {
                HStack(spacing: 12) {
                    ZStack {
                        if let art = state.artwork {
                            Image(nsImage: art)
                                .resizable()
                                .aspectRatio(contentMode: .fill)
                                .frame(width: 52, height: 52)
                                .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                        } else if let appIcon = state.appIcon(for: state.track.bundleId) {
                            Image(nsImage: appIcon)
                                .resizable()
                                .aspectRatio(contentMode: .fit)
                                .frame(width: 46, height: 46)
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
                        Text(state.track.isAvailable ? state.track.title : state.tr(.notPlaying))
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundColor(.white)
                            .lineLimit(1)

                        Text(state.track.isAvailable
                             ? (state.track.artist.isEmpty ? state.track.appName : state.track.artist)
                             : state.tr(.playersHint))
                            .font(.system(size: 11.5))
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
                                if state.lockedPlayerBundleId == state.track.bundleId && state.players.count > 1 {
                                    Image(systemName: "lock.fill")
                                        .font(.system(size: 8))
                                        .foregroundColor(.white.opacity(0.45))
                                }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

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
                            Text(state.tr(.lyrics))
                                .font(.system(size: 9, weight: .semibold))
                                .lineLimit(1)
                        }
                        .foregroundColor(state.showLyricsDrawer ? .black : .white.opacity(0.9))
                        .frame(width: 48, height: 42)
                        .background(
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .fill(state.showLyricsDrawer ? Color.white : Color.white.opacity(0.12))
                        )
                    }
                    .buttonStyle(.plain)
                    .help(state.tr(.toggleLyricsHelp))
                }

                HStack(spacing: 8) {
                    Text(formatDuration(state.liveElapsed))
                        .font(.system(size: 10, weight: .medium).monospacedDigit())
                        .foregroundColor(.white.opacity(0.52))
                        .frame(width: 32, alignment: .leading)

                    TrackScrubber(elapsed: state.liveElapsed, duration: state.track.duration) { sec in
                        state.seek(to: sec)
                    }

                    Text(formatDuration(state.track.duration))
                        .font(.system(size: 10, weight: .medium).monospacedDigit())
                        .foregroundColor(.white.opacity(0.52))
                        .frame(width: 32, alignment: .trailing)
                }

                HStack(spacing: 28) {
                    Button { state.prevTrack() } label: {
                        Image(systemName: "backward.fill").font(.system(size: 14)).frame(width: 30, height: 24)
                    }
                    Button { state.playPause() } label: {
                        Image(systemName: state.track.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                            .font(.system(size: 24)).foregroundColor(.white)
                    }
                    Button { state.nextTrack() } label: {
                        Image(systemName: "forward.fill").font(.system(size: 14)).frame(width: 30, height: 24)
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

    private var multiPlayerSwitcherBar: some View {
        HStack(spacing: 5) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    ForEach(state.players, id: \.bundleId) { player in
                        let selected = (player.bundleId == state.track.bundleId)
                        Button {
                            state.selectPlayer(player.bundleId)
                        } label: {
                            HStack(spacing: 4) {
                                Circle()
                                    .fill(player.isPlaying ? Color.green : (selected ? Color.black.opacity(0.35) : Color.white.opacity(0.35)))
                                    .frame(width: 5, height: 5)
                                if let icon = state.appIcon(for: player.bundleId) {
                                    Image(nsImage: icon)
                                        .resizable()
                                        .aspectRatio(contentMode: .fit)
                                        .frame(width: 12, height: 12)
                                        .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
                                }
                                Text(shortPlayerName(player.appName))
                                    .font(.system(size: 10, weight: .semibold))
                                    .lineLimit(1)
                            }
                            .foregroundColor(selected ? .black : .white.opacity(0.82))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Capsule().fill(selected ? Color.white : Color.white.opacity(0.11)))
                        }
                        .buttonStyle(.plain)
                        .help("\(player.appName): \(player.title)")
                    }
                }
            }

            if state.lockedPlayerBundleId != nil {
                Button {
                    state.selectPlayer(nil)
                } label: {
                    Text(state.tr(.autoMode))
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundColor(.white.opacity(0.75))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(Color.white.opacity(0.12)))
                }
                .buttonStyle(.plain)
                .help(state.tr(.autoModeHelp))
            }

            if state.activePlayingCount > 1 {
                Button {
                    state.pauseOtherPlayers()
                } label: {
                    Text(state.tr(.soloMode))
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundColor(.orange)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(Color.orange.opacity(0.18)))
                }
                .buttonStyle(.plain)
                .help(state.tr(.soloModeHelp))
            }
        }
        .frame(height: 22)
    }

    private func shortPlayerName(_ raw: String) -> String {
        let s = raw.replacingOccurrences(of: "Google ", with: "")
            .replacingOccurrences(of: "Microsoft ", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return s.isEmpty ? state.tr(.playerFallback) : s
    }

    private var lyricsDrawerView: some View {
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                switch state.lyricsState {
                case .loaded(let bundle):
                    HStack(spacing: 4) {
                        Circle().fill(bundle.isSynced ? Color.green : Color.orange).frame(width: 5.5, height: 5.5)
                        Text(bundle.source.rawValue).font(.system(size: 10, weight: .semibold)).foregroundColor(.white.opacity(0.85))
                        Text(bundle.isSynced ? state.tr(.synced) : state.tr(.plain)).font(.system(size: 9.5)).foregroundColor(.white.opacity(0.45))
                    }
                case .loading:
                    Text(state.tr(.searchingLyrics)).font(.system(size: 10, weight: .medium)).foregroundColor(.white.opacity(0.65))
                case .notFound:
                    Text(state.tr(.noLyricsFound)).font(.system(size: 10, weight: .medium)).foregroundColor(.white.opacity(0.55))
                case .idle:
                    Text(state.tr(.lyrics)).font(.system(size: 10, weight: .medium)).foregroundColor(.white.opacity(0.5))
                }

                Spacer()

                if case .loaded(let bundle) = state.lyricsState, bundle.isSynced {
                    HStack(spacing: 4) {
                        Button { state.adjustLyricsOffset(-1.0) } label: {
                            Text("-1s").font(.system(size: 9.5, weight: .semibold).monospacedDigit())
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
                            Text("+1s").font(.system(size: 9.5, weight: .semibold).monospacedDigit())
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(Capsule().fill(Color.white.opacity(0.11)))
                        }
                    }
                    .foregroundColor(.white.opacity(0.85))
                    .buttonStyle(.plain)
                    .help(state.tr(.adjustOffsetHelp))
                }

                Button { state.fetchLyricsForCurrentTrack(force: true) } label: {
                    Image(systemName: "arrow.clockwise").font(.system(size: 10, weight: .semibold))
                        .foregroundColor(.white.opacity(0.6)).frame(width: 20, height: 18)
                }
                .buttonStyle(.plain)
            }

            Group {
                switch state.lyricsState {
                case .idle:
                    Text(state.tr(.playAnySongLyrics))
                        .font(.system(size: 11.5)).foregroundColor(.white.opacity(0.45))
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                case .loading:
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small).tint(.white)
                        Text(state.tr(.checkingProviders))
                            .font(.system(size: 11)).foregroundColor(.white.opacity(0.65))
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                case .notFound:
                    Text(state.tr(.lyricsNotFoundAll))
                        .font(.system(size: 11)).foregroundColor(.white.opacity(0.5))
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
                                        .foregroundColor(isActive ? .white : (isPast ? .white.opacity(0.32) : .white.opacity(0.52)))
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
                            .font(.system(size: 12, weight: .semibold)).foregroundColor(.black)
                            .frame(width: 36, height: 24)
                            .background(Capsule().fill(state.timerTotal > 0 ? Color.orange : Color.white.opacity(0.25)))
                    }
                    .buttonStyle(.plain)

                    Button { state.resetTimer() } label: {
                        Image(systemName: "arrow.counterclockwise")
                            .font(.system(size: 11, weight: .semibold)).foregroundColor(.white.opacity(0.85))
                            .frame(width: 34, height: 24)
                            .background(Capsule().fill(Color.white.opacity(0.14)))
                    }
                    .buttonStyle(.plain)
                }
            }
            .frame(width: 132)

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                ForEach([1, 5, 15, 25], id: \.self) { mins in
                    Button { state.startTimer(minutes: mins) } label: {
                        Text("\(mins) \(state.tr(.minSuffix))")
                            .font(.system(size: 12, weight: .medium)).foregroundColor(.white)
                            .frame(maxWidth: .infinity).padding(.vertical, 11)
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

    // MARK: - System & Alerts Feed Tab

    private var systemTabView: some View {
        HStack(spacing: 10) {
            VStack(spacing: 8) {
                statBar(label: state.tr(.cpu), value: String(format: "%.1f%%", state.stats.cpuPercent), fraction: state.stats.cpuPercent / 100.0, color: .white.opacity(0.9))
                statBar(label: state.tr(.memory), value: String(format: "%.1f / %.0f GB", state.stats.ramUsedGB, state.stats.ramTotalGB), fraction: state.stats.ramUsedGB / max(1, state.stats.ramTotalGB), color: .white.opacity(0.75))
                HStack(spacing: 6) {
                    Text(String(format: "%.0f %@", state.stats.diskFreeGB, state.tr(.freeSuffix)))
                        .font(.system(size: 10, weight: .medium).monospacedDigit()).foregroundColor(.white.opacity(0.72))
                    Spacer()
                    Text("\(state.tr(.uptimePrefix)) \(state.stats.uptimeText)")
                        .font(.system(size: 10).monospacedDigit()).foregroundColor(.white.opacity(0.5))
                }
            }
            .padding(11).frame(width: 174).frame(maxHeight: .infinity)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.08)))

            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Image(systemName: "bell.fill").font(.system(size: 9.5)).foregroundColor(.white.opacity(0.7))
                    Text(state.tr(.recentAlerts)).font(.system(size: 10.5, weight: .semibold)).foregroundColor(.white.opacity(0.8))
                    Spacer()
                    Circle().fill(state.notifLogStreamActive ? Color.green : Color.orange).frame(width: 6, height: 6)
                }
                if state.notificationHistory.isEmpty {
                    Text(state.tr(.waitingNotifs))
                        .font(.system(size: 10.5)).foregroundColor(.white.opacity(0.45))
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                } else {
                    ScrollView(.vertical, showsIndicators: false) {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(state.notificationHistory.prefix(5)) { item in
                                Button { state.openNotification(item) } label: {
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text("\(item.appName) · \(item.title)")
                                            .font(.system(size: 10.5, weight: .semibold)).foregroundColor(.white).lineLimit(1)
                                        let bodyStr = state.displayNotificationBody(item)
                                        if !bodyStr.isEmpty {
                                            Text(bodyStr).font(.system(size: 10)).foregroundColor(.white.opacity(0.55)).lineLimit(1)
                                        }
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 2)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
            .padding(11).frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.08)))
        }
    }

    // MARK: - Settings Tab (Language + Permissions + Toggles + Testers)

    private var settingsTabView: some View {
        VStack(spacing: 6) {
            // 3-Language Switcher (O'zbek | Русский | English)
            HStack(spacing: 6) {
                Text(state.tr(.languageLabel))
                    .font(.system(size: 10.8, weight: .semibold))
                    .foregroundColor(.white)
                Spacer()
                HStack(spacing: 4) {
                    ForEach(AppLanguage.allCases, id: \.self) { lang in
                        Button {
                            state.setLanguage(lang)
                        } label: {
                            Text(lang.nativeName)
                                .font(.system(size: 9.8, weight: .semibold))
                                .foregroundColor(state.language == lang ? .black : .white.opacity(0.76))
                                .padding(.horizontal, 8.5)
                                .padding(.vertical, 3)
                                .background(
                                    Capsule().fill(state.language == lang ? Color.white : Color.white.opacity(0.11))
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            Divider().background(Color.white.opacity(0.12))

            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text(state.tr(.systemIntegration))
                        .font(.system(size: 10.8, weight: .semibold)).foregroundColor(.white)
                    Text(state.notifAXTrusted
                         ? (state.osdTapActive ? state.tr(.statusFullOSD) : state.tr(.statusFullPreview))
                         : state.tr(.statusGrantNeeded))
                        .font(.system(size: 9.1))
                        .foregroundColor(state.notifAXTrusted ? .green : .orange)
                        .lineLimit(1)
                }
                Spacer()
                if !state.notifAXTrusted {
                    Button(state.tr(.grantBtn)) {
                        state.requestNotificationPermission()
                    }
                    .font(.system(size: 10, weight: .semibold)).foregroundColor(.black)
                    .padding(.horizontal, 9).padding(.vertical, 3)
                    .background(Capsule().fill(Color.white))
                    .buttonStyle(.plain)
                }
            }

            HStack(spacing: 6) {
                Text(state.tr(.replaceNativeOSD))
                    .font(.system(size: 10.1, weight: .medium)).foregroundColor(.white.opacity(0.92))
                    .lineLimit(1)
                if state.osdTapActive && state.replaceNativeOSD {
                    Text(state.tr(.badgeOn))
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundColor(.green)
                        .padding(.horizontal, 4.5).padding(.vertical, 1)
                        .background(Capsule().fill(Color.green.opacity(0.18)))
                }
                Spacer()
                Toggle("", isOn: $state.replaceNativeOSD).labelsHidden().toggleStyle(.switch).controlSize(.mini)
            }

            HStack {
                Text(state.tr(.autoSongToast))
                    .font(.system(size: 10.1, weight: .medium)).foregroundColor(.white.opacity(0.92))
                    .lineLimit(1)
                Spacer()
                Toggle("", isOn: $state.enableSongChangeToast).labelsHidden().toggleStyle(.switch).controlSize(.mini)
            }

            HStack {
                Text(state.tr(.hardwareHUDs))
                    .font(.system(size: 10.1, weight: .medium)).foregroundColor(.white.opacity(0.92))
                    .lineLimit(1)
                Spacer()
                Toggle("", isOn: $state.enableSystemHUDs).labelsHidden().toggleStyle(.switch).controlSize(.mini)
            }

            HStack {
                Text(state.tr(.compactLyricsNotch))
                    .font(.system(size: 10.1, weight: .medium)).foregroundColor(.white.opacity(0.92))
                    .lineLimit(1)
                Spacer()
                Toggle("", isOn: $state.compactLyricsTicker).labelsHidden().toggleStyle(.switch).controlSize(.mini)
            }

            HStack(spacing: 5) {
                testPill(state.tr(.testAlert)) {
                    state.isPinnedOpen = false; state.setExpanded(false)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) { state.triggerRealSystemNotification() }
                }
                testPill(state.tr(.testSong)) {
                    state.isPinnedOpen = false; state.setExpanded(false)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) { state.triggerSongChangeDemo() }
                }
                testPill(state.tr(.testAirPods)) {
                    state.isPinnedOpen = false; state.setExpanded(false)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) { state.triggerAirPodsDemo() }
                }
                testPill(state.tr(.testCharge)) {
                    state.isPinnedOpen = false; state.setExpanded(false)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) { state.triggerPowerDemo() }
                }
            }
            .padding(.top, 2)
        }
        .padding(11)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 15, style: .continuous).fill(Color.white.opacity(0.08)))
    }

    private func testPill(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .font(.system(size: 10, weight: .medium))
            .foregroundColor(.white)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 4.5)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(0.12)))
            .buttonStyle(.plain)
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
