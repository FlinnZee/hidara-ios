import SwiftUI

/// Sound effects: presets, a 10-band equalizer, bass, reverb, drive, speed, and 8D.
struct SoundView: View {
    @Environment(\.dismiss) private var dismiss
    private var settings: AppSettings { AppSettings.shared }

    var body: some View {
        @Bindable var settings = AppSettings.shared
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    if settings.resting {
                        Label("Sound effects rest while you're in a Jam, so everyone hears the song the same way. Yours come back when you leave.",
                              systemImage: "headphones")
                            .font(Theme.caption).foregroundStyle(Theme.fg1)
                            .padding(14).frame(maxWidth: .infinity, alignment: .leading)
                            .background(Theme.bg2, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    // Always usable: the switch must never sit inside what it switches off
                    Toggle(isOn: $settings.fxOn) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Sound effects").font(Theme.font(17, .semibold))
                            Text(settings.fxOn ? "Your settings stay when this is off." : "Off. Change anything below to turn them back on.")
                                .font(Theme.caption).foregroundStyle(Theme.fg2)
                        }
                    }
                    .tint(Theme.accent)

                    // Still adjustable while off: changing one turns the effects back on (AppSettings.fx)
                    VStack(alignment: .leading, spacing: 26) {
                        presets
                        equalizer
                        group("Tone") {
                            slider("Bass", value: $settings.fx.bass, range: 0...15, format: { "+\(Int($0)) dB" })
                            slider("Reverb", value: $settings.fx.reverb, range: 0...1, format: percent)
                            slider("Drive", value: $settings.fx.drive, range: 0...1, format: percent)
                        }
                        group("Speed") {
                            slider("Slowed or sped up (pitch follows)", value: $settings.fx.rate, range: 0.5...1.5, step: 0.01,
                                   format: { String(format: "%.2f×", $0) }, onEnd: { Player.shared.applyRate() })
                            slider("Tempo (pitch kept)", value: $settings.fx.speed, range: 0.5...2, step: 0.05,
                                   format: { String(format: "%.2f×", $0) }, onEnd: { Player.shared.applyRate() })
                        }
                        orbit
                    }
                    .opacity(settings.fxOn ? 1 : 0.55)
                    .animation(.easeOut(duration: 0.2), value: settings.fxOn)
                }
                .padding(Theme.gutter)
            }
            // Speed comes back or goes with the switch, not only after moving a slider
            .onChange(of: settings.fxOn) { Player.shared.applyRate() }
            .background(Theme.bg1)
            .navigationTitle("Sound")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.tint(Theme.accent) }
                ToolbarItem(placement: .cancellationAction) {
                    Button("Reset") { settings.fx = .flat; Player.shared.applyRate() }.tint(Theme.fg1)
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private func percent(_ v: Float) -> String { "\(Int((v * 100).rounded()))%" }

    private var presets: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            GlassGroup(spacing: 8) {
                HStack(spacing: 8) {
                    ForEach(FxPreset.allCases) { preset in
                        let on = settings.fx == preset.settings
                        Button {
                            var next = preset.settings
                            // Keep the 8D shape the person set up, unless the preset is 8D itself
                            if preset != .eightD { next.orbitRpm = settings.fx.orbitRpm; next.orbitPath = settings.fx.orbitPath }
                            settings.fx = next
                            Player.shared.applyRate()
                        } label: {
                            Text(preset.rawValue).font(Theme.font(14, .semibold)).foregroundStyle(on ? .black : Theme.fg0)
                                .padding(.horizontal, 14).padding(.vertical, 9)
                        }
                        .buttonStyle(.plain)
                        .glass(Capsule(), tint: on ? Theme.accent : nil, interactive: true)
                    }
                }
            }
        }
        .padding(.horizontal, -Theme.gutter)
        .contentMargins(.horizontal, Theme.gutter, for: .scrollContent)
    }

    private var equalizer: some View {
        @Bindable var settings = AppSettings.shared
        return group("Equalizer") {
            HStack(alignment: .bottom, spacing: 0) {
                ForEach(0..<10, id: \.self) { i in
                    VStack(spacing: 8) {
                        Text(String(format: "%+.0f", settings.fx.eq[i])).font(Theme.font(11, .medium)).monospacedDigit()
                            .foregroundStyle(Theme.fg2)
                        VerticalSlider(value: $settings.fx.eq[i], range: -12...12).frame(height: 150)
                        Text(bandLabel(FxSettings.bands[i])).font(Theme.font(10, .medium)).foregroundStyle(Theme.fg2)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
        }
    }

    private func bandLabel(_ hz: Int) -> String { hz >= 1000 ? "\(hz / 1000)k" : "\(hz)" }

    private var orbit: some View {
        @Bindable var settings = AppSettings.shared
        return group("8D") {
            HStack(alignment: .center, spacing: 18) {
                OrbitDial(active: settings.fx.orbit > 0).frame(width: 96, height: 96)
                VStack(alignment: .leading, spacing: 6) {
                    Text("The song goes round your head. Best with headphones.").font(Theme.caption).foregroundStyle(Theme.fg1)
                    Picker("Path", selection: $settings.fx.orbitPath) {
                        Text("Round the head").tag(0)
                        Text("Ear to ear").tag(1)
                    }
                    .pickerStyle(.segmented)
                }
            }
            slider("Amount", value: $settings.fx.orbit, range: 0...1, format: percent)
            slider("Turns a minute", value: $settings.fx.orbitRpm, range: 2...15, step: 0.5, format: { String(format: "%.1f", $0) })
            slider("Height", value: $settings.fx.orbitHeight, range: 0...1, format: percent)
            slider("Room", value: $settings.fx.orbitRoom, range: 0...1, format: percent)
            Toggle("Bass stays in the middle", isOn: $settings.fx.orbitBass).tint(Theme.accent).font(Theme.body)
            Toggle("Turn the other way", isOn: $settings.fx.orbitReverse).tint(Theme.accent).font(Theme.body)
        }
    }

    private func group<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(Theme.font(20, .bold))
            VStack(alignment: .leading, spacing: 16) { content() }
                .padding(16)
                .background(Theme.bg2, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }

    private func slider(_ label: String, value: Binding<Float>, range: ClosedRange<Float>, step: Float = 0.01,
                        format: @escaping (Float) -> String, onEnd: (() -> Void)? = nil) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(label).font(Theme.body)
                Spacer()
                Text(format(value.wrappedValue)).font(Theme.font(14, .medium)).monospacedDigit().foregroundStyle(Theme.fg2)
            }
            Slider(value: value, in: range, step: step) { editing in if !editing { onEnd?() } }
                .tint(Theme.accent)
        }
    }
}

/// A vertical slider for the equalizer bands.
struct VerticalSlider: View {
    @Binding var value: Float
    let range: ClosedRange<Float>

    var body: some View {
        GeometryReader { geo in
            let h = geo.size.height
            let span = range.upperBound - range.lowerBound
            let fraction = CGFloat((value - range.lowerBound) / span)
            let mid = h * CGFloat((0 - range.lowerBound) / span)
            ZStack(alignment: .bottom) {
                Capsule().fill(Theme.bg3).frame(width: 4)
                Rectangle().fill(Theme.accent)
                    .frame(width: 4, height: abs(fraction * h - mid))
                    .offset(y: -min(fraction * h, mid))
                Circle().fill(.white).frame(width: 18, height: 18).shadow(radius: 2)
                    .offset(y: -(fraction * h) + 9)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                let f = Float(1 - min(max(g.location.y / h, 0), 1))
                value = (range.lowerBound + f * span).rounded()
            })
            .onTapGesture(count: 2) { value = 0 }
        }
    }
}

/// Where the 8D sound is: a dot going round a head, read from the audio thread.
struct OrbitDial: View {
    let active: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !active)) { timeline in
            Canvas { context, size in
                _ = timeline.date
                let r = min(size.width, size.height) / 2
                let c = CGPoint(x: size.width / 2, y: size.height / 2)
                context.stroke(Path(ellipseIn: CGRect(x: c.x - r + 4, y: c.y - r + 4, width: 2 * r - 8, height: 2 * r - 8)),
                               with: .color(Theme.fg3), lineWidth: 1)
                context.fill(Path(ellipseIn: CGRect(x: c.x - 12, y: c.y - 14, width: 24, height: 28)), with: .color(Theme.bg3))
                let az = CGFloat(FxShared.azimuth)
                let lift = CGFloat(FxShared.elevation)
                let p = CGPoint(x: c.x + sin(az) * (r - 8), y: c.y - cos(az) * (r - 8) - lift * 10)
                let dot: CGFloat = 12
                context.fill(Path(ellipseIn: CGRect(x: p.x - dot / 2, y: p.y - dot / 2, width: dot, height: dot)),
                             with: .color(active ? Theme.accent : Theme.fg2))
            }
        }
        .accessibilityLabel("Where the 8D sound is")
    }
}
