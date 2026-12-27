import AVFoundation
import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct LiteVideoEditorSidebarPanel: View {
    @ObservedObject var state: VideoEditorState
    let onExportAs: () -> Void
    let onSaveCopy: () -> Void

    private let panelWidth: CGFloat = 296

    var body: some View {
        VStack(spacing: 0) {
            if state.isPictureEditPanelActive {
                pictureTabHeaderRow
                    .padding(.horizontal, 10)
                    .padding(.top, 10)
                    .padding(.bottom, 8)
            } else {
                tabHeaderRow
                    .padding(.horizontal, 10)
                    .padding(.top, 10)
                    .padding(.bottom, 8)
            }

            Divider().opacity(0.35)

            ScrollView(.vertical, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 10) {
                    if state.isPictureEditPanelActive {
                        switch state.pictureEditTab {
                        case .adjust:
                            PictureAdjustmentsEditorView(host: state)
                        case .filter:
                            PictureFiltersEditorView(host: state)
                        }
                    } else {
                        switch state.activeTab {
                        case .edit:
                            editTabContent
                        case .zoom:
                            zoomTabContent
                        case .audio:
                            audioTabContent
                        case .canvas:
                            canvasTabContent
                        case .export:
                            exportTabContent
                        }
                    }
                }
                .padding(12)
            }
        }
        .frame(width: panelWidth)
        .frame(maxHeight: .infinity)
        .glassEffect(.regular, in: .rect(cornerRadius: 18))
    }

    private var pictureTabHeaderRow: some View {
        HStack(spacing: 4) {
            ForEach(VideoPictureEditTab.allCases) { tab in
                let isActive = state.pictureEditTab == tab
                Button {
                    withAnimation(.spring(response: 0.24, dampingFraction: 0.85)) {
                        state.pictureEditTab = tab
                    }
                } label: {
                    Text(tab.rawValue)
                        .font(.system(size: 13.5, weight: isActive ? .semibold : .medium))
                        .foregroundStyle(isActive ? Color.accentColor : Color.primary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(isActive ? Color.accentColor.opacity(0.16) : Color.clear)
                        )
                        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.primary.opacity(0.06))
        )
    }

    // MARK: - 顶部五标签切换栏（剪辑 / 运镜 / 音频 / 画布 / 导出）

    private var tabHeaderRow: some View {
        HStack(spacing: 2) {
            ForEach(VideoEditorTab.allCases) { tab in
                let isActive = state.activeTab == tab
                Button {
                    withAnimation(.spring(response: 0.24, dampingFraction: 0.85)) {
                        state.activeTab = tab
                    }
                } label: {
                    Text(tab.rawValue)
                        .font(.system(size: 12.5, weight: isActive ? .semibold : .medium))
                        .foregroundStyle(isActive ? Color.accentColor : Color.primary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(isActive ? Color.accentColor.opacity(0.16) : Color.clear)
                        )
                        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.primary.opacity(0.06))
        )
    }

    private func sectionCard<Content: View>(title: String, trailing: String? = nil, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if let trailing {
                    Text(trailing)
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            content()
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.primary.opacity(0.055))
        )
    }

    // MARK: - Tab 1: 剪辑（片段裁剪/分割/重排 + 变速 + 音频）

    private var editTabContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            // 1. 片段裁剪与操作
            sectionCard(
                title: "片段剪辑",
                trailing: state.clips.count > 1 ? "共 \(state.clips.count) 段" : TimelineClip.formattedDuration(state.sequenceDuration)
            ) {
                if let clip = state.targetClip,
                   let idx = state.clips.firstIndex(where: { $0.id == clip.id }) {
                    HStack {
                        Label(
                            clip.isPrimary ? "主视频片段 #\(idx + 1)" : (clip.url?.lastPathComponent ?? "插入片段 #\(idx + 1)"),
                            systemImage: "film"
                        )
                        .font(.system(size: 11.5, weight: .semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        Spacer()
                        Text(TimelineClip.formattedDuration(clip.duration))
                            .font(.system(size: 11, weight: .semibold).monospacedDigit())
                            .foregroundStyle(Color.accentColor)
                    }

                    // 精确微调与手动输入入点/出点
                    HStack(spacing: 8) {
                        TrimTimeEditableStepper(
                            title: "入点",
                            seconds: clip.sourceStart,
                            canDecrease: clip.sourceStart > clip.slotStart + 0.05,
                            canIncrease: clip.sourceStart + TimelineClip.minDuration < clip.sourceEnd - 0.05,
                            onStep: { delta in
                                state.updateClip(id: clip.id, sourceStart: clip.sourceStart + delta)
                            },
                            onCommitText: { text in
                                state.commitManualTrimInput(clipID: clip.id, isStart: true, text: text)
                            }
                        )

                        TrimTimeEditableStepper(
                            title: "出点",
                            seconds: clip.sourceEnd,
                            canDecrease: clip.sourceEnd - TimelineClip.minDuration > clip.sourceStart + 0.05,
                            canIncrease: clip.sourceEnd < clip.slotEnd - 0.05,
                            onStep: { delta in
                                state.updateClip(id: clip.id, sourceEnd: clip.sourceEnd + delta)
                            },
                            onCommitText: { text in
                                state.commitManualTrimInput(clipID: clip.id, isStart: false, text: text)
                            }
                        )
                    }

                    HStack(spacing: 6) {
                        Button {
                            state.splitAtPlayhead()
                        } label: {
                            Label("分割", systemImage: "scissors")
                                .font(.system(size: 11, weight: .medium))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6)
                                .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.08)))
                        }
                        .buttonStyle(.plain)
                        .disabled(!state.canSplitAtPlayhead)

                        Button {
                            state.moveClip(id: clip.id, by: -1)
                        } label: {
                            Image(systemName: "arrow.left")
                                .font(.system(size: 11, weight: .semibold))
                                .frame(width: 30, height: 26)
                                .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.08)))
                        }
                        .buttonStyle(.plain)
                        .disabled(idx == 0)

                        Button {
                            state.moveClip(id: clip.id, by: 1)
                        } label: {
                            Image(systemName: "arrow.right")
                                .font(.system(size: 11, weight: .semibold))
                                .frame(width: 30, height: 26)
                                .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.08)))
                        }
                        .buttonStyle(.plain)
                        .disabled(idx >= state.clips.count - 1)

                        Button {
                            state.removeClip(id: clip.id)
                        } label: {
                            Image(systemName: "trash")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.red)
                                .frame(width: 30, height: 26)
                                .background(RoundedRectangle(cornerRadius: 8).fill(Color.red.opacity(0.12)))
                        }
                        .buttonStyle(.plain)
                        .disabled(!state.canDeleteSelectedClip)
                    }

                    let isFullOriginalClip = state.clips.count == 1
                        && abs((state.clips.first?.sourceStart ?? 0)) < 0.01
                        && abs((state.clips.first?.sourceEnd ?? 0) - CMTimeGetSeconds(state.duration)) < 0.05
                    Button {
                        state.resetAllClipsAndTrim()
                    } label: {
                        Label("还原完整原始片段", systemImage: "arrow.counterclockwise")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(isFullOriginalClip ? Color.secondary.opacity(0.6) : Color.primary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6.5)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(Color.primary.opacity(isFullOriginalClip ? 0.04 : 0.08))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(Color.primary.opacity(isFullOriginalClip ? 0.06 : 0.14), lineWidth: 0.7)
                            )
                    }
                    .buttonStyle(.plain)
                    .disabled(isFullOriginalClip)
                }
            }

            // 2. 变速设置
            if !state.isGIF {
                sectionCard(
                    title: "局部变速",
                    trailing: state.speedSegments.isEmpty ? nil : "\(state.speedSegments.count) 段"
                ) {
                    Button {
                        let t = CMTimeGetSeconds(state.currentTime)
                        _ = state.addSpeed(at: t, rate: 2.0)
                    } label: {
                        Label("在当前播放头添加变速区", systemImage: "plus.circle.fill")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(Color.orange)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                            .background(RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(0.12)))
                    }
                    .buttonStyle(.plain)

                    if !state.speedSegments.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 5) {
                                ForEach(Array(state.speedSegments.enumerated()), id: \.element.id) { idx, seg in
                                    let sel = state.selectedSpeedId == seg.id
                                    Button {
                                        state.selectSpeed(id: seg.id)
                                        state.seek(to: CMTime(seconds: seg.startTime, preferredTimescale: 600))
                                    } label: {
                                        Text("#\(idx + 1) \(seg.formattedRate)")
                                            .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                                            .foregroundStyle(sel ? Color.white : Color.primary)
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 4)
                                            .background(Capsule().fill(sel ? Color.orange : Color.primary.opacity(0.08)))
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }

                    if let seg = state.selectedSpeedSegment {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text("倍率：\(seg.formattedRate)")
                                    .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                                Spacer()
                                Toggle("启用", isOn: Binding(
                                    get: { seg.isEnabled },
                                    set: { state.updateSpeed(id: seg.id, isEnabled: $0) }
                                ))
                                .toggleStyle(.switch)
                                .controlSize(.mini)
                                .labelsHidden()

                                Button {
                                    state.removeSpeed(id: seg.id)
                                } label: {
                                    Image(systemName: "trash")
                                        .font(.system(size: 11))
                                        .foregroundStyle(.red)
                                }
                                .buttonStyle(.plain)
                            }

                            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 5), count: 4), spacing: 5) {
                                ForEach(SpeedSegment.presets, id: \.self) { rate in
                                    let active = abs(seg.rate - rate) < 0.02
                                    Button {
                                        state.updateSpeed(id: seg.id, rate: rate)
                                    } label: {
                                        Text(String(format: "%.2gx", rate))
                                            .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                                            .foregroundStyle(active ? .white : .primary)
                                            .frame(maxWidth: .infinity)
                                            .padding(.vertical, 5)
                                            .background(RoundedRectangle(cornerRadius: 6).fill(active ? Color.orange : Color.primary.opacity(0.07)))
                                    }
                                    .buttonStyle(.plain)
                                }
                            }

                            Slider(
                                value: Binding(
                                    get: { seg.rate },
                                    set: { state.updateSpeed(id: seg.id, rate: $0) }
                                ),
                                in: SpeedSegment.minRate...SpeedSegment.maxRate,
                                onEditingChanged: { editing in
                                    if editing { state.beginSpeedEdit(id: seg.id) } else { state.endSpeedEdit(id: seg.id) }
                                }
                            )
                            .controlSize(.small)
                        }
                        .padding(.top, 2)
                    } else {
                        Text("点击时间轴“变速”轨或上方按钮可添加快/慢放区间（自动保留人声原调）。")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    // MARK: - Tab 2b: 音频（音频管理 + 音频调整：音量 / 音频高低 / 变声效果）

    private var audioTabContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !state.isGIF {
                let hasBGM = state.backgroundMusic != nil
                let isTargetBGM = hasBGM && state.selectedAudioEditTarget == .backgroundMusic

                // 1. 第一个标签组：音频（原片音频开启关闭 + 添加音频）
                sectionCard(title: "音频") {
                    // 原片音频行（点击选中作为调整目标，右侧开启/关闭）
                    HStack(spacing: 8) {
                        Button {
                            state.selectedAudioEditTarget = .original
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: state.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(!isTargetBGM ? Color.accentColor : Color.secondary)
                                    .frame(width: 16)
                                Text("原片音频")
                                    .font(.system(size: 11.5, weight: !isTargetBGM ? .semibold : .medium))
                                    .foregroundStyle(Color.primary)
                                if !state.hasOriginalAudioTrack {
                                    Text("无音轨")
                                        .font(.system(size: 9.5, weight: .medium))
                                        .foregroundStyle(.secondary)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1.5)
                                        .background(Capsule().fill(Color.primary.opacity(0.08)))
                                }
                                Spacer(minLength: 0)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        Toggle(
                            "",
                            isOn: Binding(
                                get: { !state.isMuted },
                                set: { enabled in
                                    let muted = !enabled
                                    state.originalAudioSettings.isMuted = muted
                                    state.exportSettings.audioMode = muted ? .mute : .keep
                                    state.syncPlayerAudioWithExportSettings()
                                }
                            )
                        )
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .labelsHidden()
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 7)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(!isTargetBGM ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.05))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(!isTargetBGM ? Color.accentColor.opacity(0.55) : Color.clear, lineWidth: 1)
                    )

                    // 已添加的音频行（若存在：点击选中作为调整目标，支持开启/关闭、循环、删除）
                    if let bgm = state.backgroundMusic {
                        HStack(spacing: 6) {
                            Button {
                                state.selectedAudioEditTarget = .backgroundMusic
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "waveform")
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundStyle(isTargetBGM ? Color.accentColor : Color.secondary)
                                        .frame(width: 16)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(bgm.title)
                                            .font(.system(size: 11.5, weight: isTargetBGM ? .semibold : .medium))
                                            .foregroundStyle(Color.primary)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                        Text(VideoEditorState.formatPrecisionTime(bgm.durationSeconds))
                                            .font(.system(size: 9.5).monospacedDigit())
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer(minLength: 0)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            Button {
                                state.backgroundMusic?.loop.toggle()
                            } label: {
                                Image(systemName: "repeat")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(bgm.loop ? Color.accentColor : Color.secondary)
                                    .frame(width: 22, height: 22)
                                    .background(RoundedRectangle(cornerRadius: 6).fill(bgm.loop ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.06)))
                            }
                            .buttonStyle(.plain)

                            Toggle(
                                "",
                                isOn: Binding(
                                    get: { !(state.backgroundMusic?.settings.isMuted ?? false) },
                                    set: { enabled in
                                        state.backgroundMusic?.settings.isMuted = !enabled
                                    }
                                )
                            )
                            .toggleStyle(.switch)
                            .controlSize(.small)
                            .labelsHidden()

                            Button {
                                state.removeBackgroundMusic()
                            } label: {
                                Image(systemName: "trash")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(.red)
                                    .frame(width: 22, height: 22)
                                    .background(RoundedRectangle(cornerRadius: 6).fill(Color.red.opacity(0.12)))
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 7)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(isTargetBGM ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.05))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(isTargetBGM ? Color.accentColor.opacity(0.55) : Color.clear, lineWidth: 1)
                        )
                    }

                    Button {
                        presentAudioFilePicker()
                    } label: {
                        Label(
                            state.backgroundMusic == nil ? "添加音频" : "更换音频",
                            systemImage: "music.note.list"
                        )
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.accentColor))
                    }
                    .buttonStyle(.plain)
                }

                // 2. 下一个标签组：音频调整（依次为：音量、音频高低、变声效果）
                sectionCard(
                    title: "音频调整",
                    trailing: isTargetBGM ? (state.backgroundMusic?.title ?? "添加音频") : "原片音频"
                ) {
                    if hasBGM {
                        HStack(spacing: 5) {
                            ForEach(VideoAudioEditTarget.allCases) { target in
                                let active = (target == .backgroundMusic) == isTargetBGM
                                Button {
                                    state.selectedAudioEditTarget = target
                                } label: {
                                    Text(target.rawValue)
                                        .font(.system(size: 10.5, weight: active ? .semibold : .medium))
                                        .foregroundStyle(active ? .white : .primary)
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 4)
                                        .background(
                                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                                .fill(active ? Color.accentColor : Color.primary.opacity(0.07))
                                        )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    let activeSettingsBinding: Binding<VideoAudioTrackSettings> = isTargetBGM
                        ? Binding(
                            get: { state.backgroundMusic?.settings ?? .init() },
                            set: { state.backgroundMusic?.settings = $0 }
                        )
                        : $state.originalAudioSettings

                    if !isTargetBGM && !state.hasOriginalAudioTrack {
                        HStack(spacing: 6) {
                            Image(systemName: "info.circle")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                            Text("该视频不包含原声音轨，可在上方添加背景音乐。")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 2)
                    }

                    audioTrackControlsView(
                        settings: activeSettingsBinding,
                        resetLabel: "重置音频调整"
                    )
                    .disabled(!isTargetBGM && !state.hasOriginalAudioTrack)
                    .opacity((!isTargetBGM && !state.hasOriginalAudioTrack) ? 0.5 : 1.0)
                }
            }
        }
    }

    @ViewBuilder
    private func audioTrackControlsView(
        settings: Binding<VideoAudioTrackSettings>,
        resetLabel: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            // 1. 音量
            VStack(spacing: 4) {
                HStack {
                    Text("音量").font(.system(size: 11)).foregroundStyle(.secondary)
                    Spacer()
                    Text("\(Int(round(settings.wrappedValue.volume * 100)))%")
                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                }
                Slider(
                    value: Binding(
                        get: { settings.wrappedValue.volume },
                        set: { settings.wrappedValue.volume = $0 }
                    ),
                    in: 0...2.0
                )
                .controlSize(.small)
            }

            // 2. 音频高低
            VStack(spacing: 4) {
                HStack {
                    Text("音频高低").font(.system(size: 11)).foregroundStyle(.secondary)
                    Spacer()
                    let p = settings.wrappedValue.pitchSemitones
                    Text(String(format: "%+.1f 半音", p))
                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                }
                Slider(
                    value: Binding(
                        get: { settings.wrappedValue.pitchSemitones },
                        set: { settings.wrappedValue.pitchSemitones = $0 }
                    ),
                    in: -12.0...12.0,
                    step: 0.5
                )
                .controlSize(.small)
            }

            // 3. 变声效果
            VStack(alignment: .leading, spacing: 4) {
                Text("变声效果").font(.system(size: 11)).foregroundStyle(.secondary)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 5), count: 3), spacing: 5) {
                    ForEach(AudioVoiceEffectPreset.allCases) { preset in
                        let active = settings.wrappedValue.voicePreset == preset
                        Button {
                            var copy = settings.wrappedValue
                            copy.voicePreset = preset
                            copy.pitchSemitones = preset.defaultPitchSemitones
                            settings.wrappedValue = copy
                        } label: {
                            Text(preset.rawValue)
                                .font(.system(size: 10.5, weight: active ? .semibold : .medium))
                                .foregroundStyle(active ? .white : .primary)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 5)
                                .background(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .fill(active ? Color.accentColor : Color.primary.opacity(0.07))
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            if !settings.wrappedValue.isDefault {
                Button {
                    var fresh = VideoAudioTrackSettings()
                    fresh.isMuted = settings.wrappedValue.isMuted
                    settings.wrappedValue = fresh
                } label: {
                    Text(resetLabel)
                        .font(.system(size: 10.5, weight: .medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 5)
                        .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(0.07)))
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func presentAudioFilePicker() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.audio, .mp3, .mpeg4Audio, .wav, .aiff]
        panel.prompt = "选择音频"
        panel.message = "选择作为视频背景音乐的音频文件"
        let handleResult: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let url = panel.url else { return }
            state.setBackgroundMusicURL(url)
        }
        if let win = NSApp.keyWindow ?? NSApp.windows.first {
            panel.beginSheetModal(for: win, completionHandler: handleResult)
        } else {
            handleResult(panel.runModal())
        }
    }

    // MARK: - Tab 2: 运镜（聚焦点 / 缩放倍数 / 过渡时长）

    private var zoomTabContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionCard(
                title: "运镜镜头管理",
                trailing: state.zoomSegments.isEmpty ? nil : "\(state.zoomSegments.count) 个镜头"
            ) {
                Button {
                    let t = CMTimeGetSeconds(state.currentTime)
                    _ = state.addZoom(at: t)
                } label: {
                    Label("在播放头添加局部放大 (Z)", systemImage: "plus.magnifyingglass")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(Color(red: 0.44, green: 0.36, blue: 0.94))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Color(red: 0.44, green: 0.36, blue: 0.94).opacity(0.14)))
                }
                .buttonStyle(.plain)

                if !state.zoomSegments.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 5) {
                            ForEach(Array(state.zoomSegments.enumerated()), id: \.element.id) { idx, seg in
                                let sel = state.selectedZoomId == seg.id
                                Button {
                                    state.selectZoom(id: seg.id)
                                    state.seek(to: CMTime(seconds: seg.startTime + seg.duration * 0.5, preferredTimescale: 600))
                                } label: {
                                    Text("#\(idx + 1) \(seg.formattedZoomLevel)")
                                        .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                                        .foregroundStyle(sel ? Color.white : Color.primary)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 4)
                                        .background(Capsule().fill(sel ? Color(red: 0.44, green: 0.36, blue: 0.94) : Color.primary.opacity(0.08)))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }

            if let seg = state.selectedZoomSegment {
                sectionCard(title: "选中运镜参数") {
                    HStack {
                        Text("\(VideoEditorState.formatPrecisionTime(seg.startTime)) – \(VideoEditorState.formatPrecisionTime(seg.endTime))")
                            .font(.system(size: 11, weight: .medium).monospacedDigit())
                            .foregroundStyle(.secondary)
                        Spacer()
                        Toggle("", isOn: Binding(
                            get: { seg.isEnabled },
                            set: { state.updateZoom(id: seg.id, isEnabled: $0) }
                        ))
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                        .labelsHidden()

                        Button {
                            state.removeZoom(id: seg.id)
                        } label: {
                            Image(systemName: "trash")
                                .font(.system(size: 11))
                                .foregroundStyle(.red)
                        }
                        .buttonStyle(.plain)
                    }

                    if state.hasMouseTrackingData {
                        Picker("", selection: Binding(
                            get: { seg.zoomType },
                            set: { state.updateZoom(id: seg.id, zoomType: $0) }
                        )) {
                            ForEach(ZoomType.allCases, id: \.self) { t in
                                Text(t.displayName).tag(t)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                    }

                    // 放大倍率
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Text("放大倍率")
                                .font(.system(size: 11))
                            Spacer()
                            Text(seg.formattedZoomLevel)
                                .font(.system(size: 11, weight: .semibold).monospacedDigit())
                        }
                        HStack(spacing: 5) {
                            ForEach([1.5, 2.0, 2.5, 3.0], id: \.self) { preset in
                                let active = abs(Double(seg.zoomLevel) - preset) < 0.08
                                Button {
                                    state.updateZoom(id: seg.id, zoomLevel: CGFloat(preset))
                                } label: {
                                    Text(String(format: "%.1fx", preset))
                                        .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                                        .foregroundStyle(active ? .white : .primary)
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 4)
                                        .background(RoundedRectangle(cornerRadius: 6).fill(active ? Color.accentColor : Color.primary.opacity(0.08)))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        Slider(
                            value: Binding(
                                get: { Double(seg.zoomLevel) },
                                set: { state.updateZoom(id: seg.id, zoomLevel: CGFloat($0)) }
                            ),
                            in: Double(ZoomSegment.minZoomLevel)...Double(ZoomSegment.maxZoomLevel),
                            onEditingChanged: { editing in
                                if editing { state.beginZoomEdit(id: seg.id) } else { state.endZoomEdit(id: seg.id) }
                            }
                        )
                        .controlSize(.small)
                    }

                    if seg.zoomType == .manual || !state.hasMouseTrackingData {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text("焦点区域")
                                    .font(.system(size: 11))
                                Spacer()
                                Button("居中") {
                                    state.updateZoom(id: seg.id, zoomCenter: CGPoint(x: 0.5, y: 0.5))
                                }
                                .font(.system(size: 10.5, weight: .medium))
                                .buttonStyle(.plain)
                                .foregroundStyle(Color.accentColor)
                            }

                            SidebarZoomCenterPicker(
                                center: Binding(
                                    get: { seg.zoomCenter },
                                    set: { state.updateZoom(id: seg.id, zoomCenter: $0) }
                                ),
                                previewImage: state.frameThumbnails.first,
                                onEditingChanged: { editing in
                                    if editing { state.beginZoomEdit(id: seg.id) } else { state.endZoomEdit(id: seg.id) }
                                }
                            )

                            Text("提示：也可直接在左侧视频预览画面中点击或拖拽锚点")
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text("跟随敏捷度")
                                    .font(.system(size: 11))
                                Spacer()
                                Text(String(format: "%.1f", seg.followSpeed))
                                    .font(.system(size: 10.5).monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            Slider(
                                value: Binding(
                                    get: { seg.followSpeed },
                                    set: { state.updateZoom(id: seg.id, followSpeed: $0) }
                                ),
                                in: AutoFocusSettings.minFollowSpeed...AutoFocusSettings.maxFollowSpeed,
                                onEditingChanged: { editing in
                                    if editing {
                                        state.beginZoomEdit(id: seg.id)
                                    } else {
                                        state.endZoomEdit(id: seg.id)
                                    }
                                }
                            )
                            .controlSize(.small)
                        }
                    }
                }
            } else {
                sectionCard(title: "说明") {
                    Text("在需要重点放大的片段添加“运镜”块，播放至此区间时将平滑推近至指定位置并自动拉回。")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }

            sectionCard(title: "推拉过渡缓动") {
                HStack {
                    Text("入场 / 退场耗时")
                        .font(.system(size: 11))
                    Spacer()
                    Text(String(format: "%.2fs", state.zoomTransitionDuration))
                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                }
                Slider(
                    value: $state.zoomTransitionDuration,
                    in: ZoomCalculator.transitionDurationRange,
                    onEditingChanged: { editing in
                        if editing {
                            state.beginZoomTransitionDurationEdit()
                        } else {
                            state.endZoomTransitionDurationEdit()
                        }
                    }
                )
                .controlSize(.small)
            }

            // 运镜内转场管理
            if !state.isGIF {
                sectionCard(
                    title: "转场效果",
                    trailing: state.transitions.isEmpty ? nil : "\(state.transitions.count) 处"
                ) {
                    Button {
                        _ = state.addTransition(at: CMTimeGetSeconds(state.currentTime))
                    } label: {
                        Label("在当前播放位置添加转场", systemImage: "sparkles.rectangle.stack")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.accentColor))
                    }
                    .buttonStyle(.plain)

                    if !state.transitions.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 5) {
                                ForEach(Array(state.transitions.enumerated()), id: \.element.id) { idx, tr in
                                    let active = state.selectedTransitionId == tr.id
                                    Button {
                                        state.selectTransition(id: tr.id)
                                        state.seek(to: CMTime(seconds: tr.startTime + tr.duration * 0.5, preferredTimescale: 600))
                                    } label: {
                                        Text("\(tr.style.rawValue) #\(idx + 1)")
                                            .font(.system(size: 10.5, weight: active ? .semibold : .medium))
                                            .foregroundStyle(active ? .white : .primary)
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 4)
                                            .background(Capsule().fill(active ? Color.accentColor : Color.primary.opacity(0.08)))
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }

                        if let tr = state.transitions.first(where: { $0.id == state.selectedTransitionId }) ?? state.transitions.first {
                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    Toggle(
                                        "启用",
                                        isOn: Binding(
                                            get: { tr.isEnabled },
                                            set: { state.updateTransition(id: tr.id, isEnabled: $0) }
                                        )
                                    )
                                    .toggleStyle(.switch)
                                    .controlSize(.mini)
                                    .font(.system(size: 11))

                                    Spacer()
                                    Button {
                                        state.removeTransition(id: tr.id)
                                    } label: {
                                        Image(systemName: "trash")
                                            .font(.system(size: 10.5, weight: .semibold))
                                            .foregroundStyle(.red)
                                    }
                                    .buttonStyle(.plain)
                                    .help("删除转场")
                                }

                                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 5), count: 3), spacing: 5) {
                                    ForEach(VideoTransitionStyle.allCases) { style in
                                        let active = tr.style == style
                                        Button {
                                            state.updateTransition(id: tr.id, style: style)
                                        } label: {
                                            VStack(spacing: 2) {
                                                Image(systemName: style.iconName)
                                                    .font(.system(size: 11.5))
                                                Text(style.rawValue)
                                                    .font(.system(size: 9.5, weight: active ? .semibold : .medium))
                                                    .lineLimit(1)
                                            }
                                            .foregroundStyle(active ? .white : .primary)
                                            .frame(maxWidth: .infinity)
                                            .padding(.vertical, 5)
                                            .background(
                                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                                    .fill(active ? Color.accentColor : Color.primary.opacity(0.07))
                                            )
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }

                                VStack(spacing: 4) {
                                    HStack {
                                        Text("开始时间点").font(.system(size: 10.5)).foregroundStyle(.secondary)
                                        Spacer()
                                        Text(VideoEditorState.formatPrecisionTime(tr.startTime))
                                            .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                                    }
                                    let maxStart = max(0.01, CMTimeGetSeconds(state.timelineDuration) - VideoTransitionSegment.minDuration)
                                    Slider(
                                        value: Binding(
                                            get: { min(max(0, tr.startTime), maxStart) },
                                            set: { state.updateTransition(id: tr.id, startTime: $0) }
                                        ),
                                        in: 0...maxStart,
                                        onEditingChanged: { editing in
                                            if editing { state.beginTransitionEdit(id: tr.id) } else { state.endTransitionEdit(id: tr.id) }
                                        }
                                    )
                                    .controlSize(.small)
                                    .disabled(CMTimeGetSeconds(state.timelineDuration) <= VideoTransitionSegment.minDuration + 0.01)
                                }

                                VStack(spacing: 4) {
                                    HStack {
                                        Text("转场时长").font(.system(size: 10.5)).foregroundStyle(.secondary)
                                        Spacer()
                                        Text(String(format: "%.1fs", tr.duration))
                                            .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                                    }
                                    let maxDur = max(
                                        VideoTransitionSegment.minDuration + 0.01,
                                        min(VideoTransitionSegment.maxDuration, max(VideoTransitionSegment.minDuration, CMTimeGetSeconds(state.timelineDuration)))
                                    )
                                    Slider(
                                        value: Binding(
                                            get: { min(max(VideoTransitionSegment.minDuration, tr.duration), maxDur) },
                                            set: { state.updateTransition(id: tr.id, duration: $0) }
                                        ),
                                        in: VideoTransitionSegment.minDuration...maxDur,
                                        onEditingChanged: { editing in
                                            if editing { state.beginTransitionEdit(id: tr.id) } else { state.endTransitionEdit(id: tr.id) }
                                        }
                                    )
                                    .controlSize(.small)
                                }
                            }
                            .padding(.top, 4)
                        }
                    } else {
                        Text("点击上方按钮在当前指针处添加转场效果（淡入淡出 / 叠化 / 推入 / 推进）。")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    // MARK: - Tab 3: 画布（比例 / 背景渐变 / 纯色 / 壁纸 / 内边距圆角阴影）

    @State private var selectedSolidColor: Color = .black

    private var canvasTabContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionCard(title: "画面比例") {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 5), count: 3), spacing: 5) {
                    ForEach(VideoEditorAspectRatioOption.allCases) { option in
                        let active = state.backgroundAspectRatio == option
                        Button {
                            state.updateBackgroundStyle(aspectRatio: option)
                        } label: {
                            Text(option.rawValue.replacingOccurrences(of: " 横屏", with: "").replacingOccurrences(of: " 传统", with: "").replacingOccurrences(of: " 方形", with: "").replacingOccurrences(of: " 竖屏", with: ""))
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(active ? .white : .primary)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 5)
                                .background(RoundedRectangle(cornerRadius: 7).fill(active ? Color.accentColor : Color.primary.opacity(0.07)))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            sectionCard(title: "画布背景") {
                HStack(spacing: 5) {
                    bgModeButton(title: "无背景", isActive: state.backgroundStyle == .none) {
                        state.updateBackgroundStyle(
                            style: VideoEditorBackgroundStyle.none,
                            padding: 0,
                            shadow: 0,
                            cornerRadius: 0
                        )
                    }
                    bgModeButton(
                        title: "渐变",
                        isActive: {
                            if case .gradient = state.backgroundStyle { return true }
                            return false
                        }()
                    ) {
                        state.updateBackgroundStyle(
                            style: .gradient(VideoEditorGradientPreset.allPresets[0]),
                            padding: max(state.backgroundPadding, 44),
                            shadow: max(state.backgroundShadowIntensity, 0.55),
                            cornerRadius: max(state.backgroundCornerRadius, 16)
                        )
                    }
                    bgModeButton(
                        title: "纯色",
                        isActive: {
                            if case .solidColor = state.backgroundStyle { return true }
                            return false
                        }()
                    ) {
                        state.updateBackgroundStyle(
                            style: .solidColor(VideoEditorCodableColor.presets[0].color),
                            padding: max(state.backgroundPadding, 44),
                            shadow: max(state.backgroundShadowIntensity, 0.55),
                            cornerRadius: max(state.backgroundCornerRadius, 16)
                        )
                    }
                    bgModeButton(title: "图片", isActive: state.backgroundStyle.isWallpaper) {
                        chooseWallpaperImage()
                    }
                }

                if case .gradient(let current) = state.backgroundStyle {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 4), spacing: 6) {
                        ForEach(VideoEditorGradientPreset.allPresets) { preset in
                            let selected = preset.id == current.id
                            Button {
                                state.updateBackgroundStyle(style: .gradient(preset))
                            } label: {
                                LinearGradient(colors: preset.swiftUIColors, startPoint: .topLeading, endPoint: .bottomTrailing)
                                    .frame(height: 28)
                                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                                            .strokeBorder(selected ? Color.white : Color.clear, lineWidth: 2)
                                    )
                            }
                            .buttonStyle(.plain)
                            .help(preset.name)
                        }
                    }
                    .padding(.top, 4)
                }

                if case .solidColor(let currentColor) = state.backgroundStyle {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 4), spacing: 6) {
                        ForEach(VideoEditorCodableColor.presets, id: \.name) { item in
                            let selected = currentColor == item.color
                            Button {
                                state.updateBackgroundStyle(style: .solidColor(item.color))
                            } label: {
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(item.color.swiftUIColor)
                                    .frame(height: 24)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                                            .strokeBorder(selected ? Color.accentColor : Color.primary.opacity(0.18), lineWidth: selected ? 2 : 1)
                                    )
                            }
                            .buttonStyle(.plain)
                            .help(item.name)
                        }
                    }
                    .padding(.top, 4)
                }

                if case .image(let url) = state.backgroundStyle {
                    wallpaperControls(url: url, isBlurred: false)
                } else if case .blurredImage(let url) = state.backgroundStyle {
                    wallpaperControls(url: url, isBlurred: true)
                }
            }

            sectionCard(title: "边框与圆角阴影") {
                canvasSliderRow(title: "内边距", valueText: "\(Int(state.backgroundPadding))px") {
                    Slider(
                        value: Binding(
                            get: { Double(state.backgroundPadding) },
                            set: { state.updateBackgroundStyle(padding: CGFloat($0), recordUndo: false) }
                        ),
                        in: 0...120,
                        onEditingChanged: { editing in
                            if editing {
                                state.beginBackgroundDragEdit()
                            } else {
                                state.endBackgroundDragEdit()
                            }
                        }
                    )
                    .controlSize(.small)
                }

                canvasSliderRow(title: "视频圆角", valueText: "\(Int(state.backgroundCornerRadius))px") {
                    Slider(
                        value: Binding(
                            get: { Double(state.backgroundCornerRadius) },
                            set: { state.updateBackgroundStyle(cornerRadius: CGFloat($0), recordUndo: false) }
                        ),
                        in: 0...48,
                        onEditingChanged: { editing in
                            if editing {
                                state.beginBackgroundDragEdit()
                            } else {
                                state.endBackgroundDragEdit()
                            }
                        }
                    )
                    .controlSize(.small)
                }

                canvasSliderRow(title: "投影强度", valueText: "\(Int(state.backgroundShadowIntensity * 100))%") {
                    Slider(
                        value: Binding(
                            get: { Double(state.backgroundShadowIntensity) },
                            set: { state.updateBackgroundStyle(shadow: CGFloat($0), recordUndo: false) }
                        ),
                        in: 0...1,
                        onEditingChanged: { editing in
                            if editing {
                                state.beginBackgroundDragEdit()
                            } else {
                                state.endBackgroundDragEdit()
                            }
                        }
                    )
                    .controlSize(.small)
                }

                Button("重置画布与背景") {
                    state.resetBackground()
                }
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .padding(.top, 2)
                .buttonStyle(.plain)
            }
        }
    }

    private func wallpaperControls(url: URL, isBlurred: Bool) -> some View {
        HStack {
            Text(url.lastPathComponent)
                .font(.system(size: 10.5))
                .lineLimit(1)
                .truncationMode(.middle)
                .foregroundStyle(.secondary)
            Spacer()
            Toggle("高斯模糊", isOn: Binding(
                get: { isBlurred },
                set: { blurOn in
                    state.updateBackgroundStyle(style: blurOn ? .blurredImage(url) : .image(url))
                }
            ))
            .toggleStyle(.switch)
            .controlSize(.mini)
            Button("更换") { chooseWallpaperImage() }
                .font(.system(size: 10.5, weight: .medium))
                .buttonStyle(.plain)
                .foregroundStyle(Color.accentColor)
        }
        .padding(.top, 4)
    }

    private func chooseWallpaperImage() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.image]
        panel.prompt = "设为背景"
        let handle: (NSApplication.ModalResponse) -> Void = { resp in
            guard resp == .OK, let url = panel.url else { return }
            state.updateBackgroundStyle(
                style: .blurredImage(url),
                padding: max(state.backgroundPadding, 44),
                shadow: max(state.backgroundShadowIntensity, 0.55),
                cornerRadius: max(state.backgroundCornerRadius, 16)
            )
        }
        if let window = NSApp.keyWindow ?? NSApp.windows.first {
            panel.beginSheetModal(for: window, completionHandler: handle)
        } else {
            handle(panel.runModal())
        }
    }

    private func bgModeButton(title: String, isActive: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(isActive ? .white : .primary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 7).fill(isActive ? Color.accentColor : Color.primary.opacity(0.07)))
        }
        .buttonStyle(.plain)
    }

    private func canvasSliderRow<S: View>(title: String, valueText: String, @ViewBuilder slider: () -> S) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(title).font(.system(size: 11))
                Spacer()
                Text(valueText)
                    .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            slider()
        }
    }

    // MARK: - Tab 4: 导出（格式 / 画质 / 分辨率 / 预估体积 / 导出动作）

    private var exportTabContent: some View {
        let outputVideoSize = state.exportSettings.exportSize(from: state.naturalSize)
        let canvasFinalSize = VideoEditorExportLayout.canvasSize(
            exportSize: outputVideoSize,
            backgroundStyle: state.backgroundStyle,
            padding: state.backgroundPadding
        )

        return VStack(alignment: .leading, spacing: 10) {
            sectionCard(title: "输出信息概览") {
                detailRow(label: "原片分辨率", value: state.resolutionString)
                detailRow(label: "输出画布", value: "\(Int(canvasFinalSize.width)) × \(Int(canvasFinalSize.height))")
                detailRow(label: "成片时长", value: state.formattedOutputDuration)
                detailRow(
                    label: "预估体积",
                    value: state.estimatedFileSize > 0
                        ? ByteCountFormatter.string(fromByteCount: state.estimatedFileSize, countStyle: .file)
                        : "计算中..."
                )
            }

            if !state.isGIF {
                sectionCard(title: "封装格式与画质") {
                    HStack {
                        Text("格式").font(.system(size: 11))
                        Spacer()
                        Picker("", selection: $state.exportSettings.format) {
                            ForEach(VideoEditorExportFormat.allCases) { fmt in
                                Text(fmt.rawValue).tag(fmt)
                            }
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 150)
                        .labelsHidden()
                    }

                    HStack {
                        Text("画质").font(.system(size: 11))
                        Spacer()
                        Picker("", selection: $state.exportSettings.quality) {
                            ForEach(ExportQuality.allCases) { q in
                                Text(q.rawValue).tag(q)
                            }
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 170)
                        .labelsHidden()
                    }
                }
            }

            sectionCard(title: "输出分辨率预设") {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 5), count: 3), spacing: 5) {
                    ForEach(ExportDimensionPreset.percentagePresets) { preset in
                        let active = state.exportSettings.dimensionPreset == preset
                        Button {
                            state.exportSettings.dimensionPreset = preset
                        } label: {
                            Text(preset.rawValue)
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(active ? .white : .primary)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 5)
                                .background(RoundedRectangle(cornerRadius: 7).fill(active ? Color.accentColor : Color.primary.opacity(0.07)))
                        }
                        .buttonStyle(.plain)
                    }

                    let customActive = state.exportSettings.dimensionPreset == .custom
                    Button {
                        if state.naturalSize.width > 0 {
                            state.exportSettings.customWidth = Int(state.naturalSize.width) & ~1
                            state.exportSettings.customHeight = Int(state.naturalSize.height) & ~1
                        }
                        state.exportSettings.dimensionPreset = .custom
                    } label: {
                        Text("自定义")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(customActive ? .white : .primary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 5)
                            .background(RoundedRectangle(cornerRadius: 7).fill(customActive ? Color.accentColor : Color.primary.opacity(0.07)))
                    }
                    .buttonStyle(.plain)
                }

                if state.exportSettings.dimensionPreset == .custom {
                    HStack(spacing: 8) {
                        HStack(spacing: 4) {
                            Text("W").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(.secondary)
                            TextField(
                                "1920",
                                value: Binding(
                                    get: { state.exportSettings.customWidth },
                                    set: { state.exportSettings.customWidth = max(16, min(7680, $0)) }
                                ),
                                format: .number
                            )
                            .textFieldStyle(.roundedBorder)
                            .controlSize(.small)
                        }
                        HStack(spacing: 4) {
                            Text("H").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(.secondary)
                            TextField(
                                "1080",
                                value: Binding(
                                    get: { state.exportSettings.customHeight },
                                    set: { state.exportSettings.customHeight = max(16, min(7680, $0)) }
                                ),
                                format: .number
                            )
                            .textFieldStyle(.roundedBorder)
                            .controlSize(.small)
                        }
                    }
                    .padding(.top, 4)
                }
            }

            sectionCard(title: "导出与保存") {
                Button {
                    onExportAs()
                } label: {
                    Label("另存为导出文件...", systemImage: "square.and.arrow.down.on.square")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.accentColor))
                }
                .buttonStyle(.plain)
                .disabled(state.isExporting)

                Button {
                    onSaveCopy()
                } label: {
                    Label("导出副本至当前目录", systemImage: "square.and.arrow.down")
                        .font(.system(size: 11.5, weight: .medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7)
                        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.primary.opacity(0.08)))
                }
                .buttonStyle(.plain)
                .disabled(state.isExporting)

                Text("提示：左上角图标组同样支持 [截帧 | 另存 | 保存 | 完成(覆盖)]。")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func detailRow(label: String, value: String) -> some View {
        HStack {
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .font(.system(size: 11, weight: .semibold).monospacedDigit())
        }
    }
}

// MARK: - 侧边栏迷你聚焦中心点选择器

private struct SidebarZoomCenterPicker: View {
    @Binding var center: CGPoint
    let previewImage: NSImage?
    var onEditingChanged: (Bool) -> Void

    private let w: CGFloat = 248
    private var h: CGFloat { w * 9.0 / 16.0 }
    @State private var isDragging = false

    var body: some View {
        ZStack {
            if let img = previewImage {
                Image(nsImage: img)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: w, height: h)
                    .clipped()
            } else {
                Rectangle()
                    .fill(Color.black.opacity(0.35))
                    .frame(width: w, height: h)
            }

            // 九宫格辅助参考点
            ForEach([0.2, 0.5, 0.8], id: \.self) { gx in
                ForEach([0.2, 0.5, 0.8], id: \.self) { gy in
                    Circle()
                        .fill(Color.white.opacity(0.35))
                        .frame(width: 4, height: 4)
                        .position(x: CGFloat(gx) * w, y: CGFloat(gy) * h)
                }
            }

            // 选中框与准星
            RoundedRectangle(cornerRadius: 4)
                .strokeBorder(Color(red: 0.44, green: 0.36, blue: 0.94), lineWidth: 1.5)
                .background(Color(red: 0.44, green: 0.36, blue: 0.94).opacity(0.18))
                .frame(width: w * 0.42, height: h * 0.42)
                .position(x: center.x * w, y: center.y * h)

            ZStack {
                Circle()
                    .strokeBorder(Color.white, lineWidth: 2)
                    .frame(width: 20, height: 20)
                Circle()
                    .fill(Color.white)
                    .frame(width: 4, height: 4)
            }
            .shadow(color: .black.opacity(0.5), radius: 2)
            .position(x: center.x * w, y: center.y * h)
        }
        .frame(width: w, height: h)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.white.opacity(0.2), lineWidth: 1)
        )
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    if !isDragging {
                        isDragging = true
                        onEditingChanged(true)
                    }
                    center = CGPoint(
                        x: max(0.05, min(value.location.x / w, 0.95)),
                        y: max(0.05, min(value.location.y / h, 0.95))
                    )
                }
                .onEnded { value in
                    center = CGPoint(
                        x: max(0.05, min(value.location.x / w, 0.95)),
                        y: max(0.05, min(value.location.y / h, 0.95))
                    )
                    isDragging = false
                    onEditingChanged(false)
                }
        )
    }
}

/// 支持直接手动输入（mm:ss.s 或秒数）与 ±0.1s 步进的入点/出点编辑器
private struct TrimTimeEditableStepper: View {
    let title: String
    let seconds: Double
    let canDecrease: Bool
    let canIncrease: Bool
    let onStep: (Double) -> Void
    let onCommitText: (String) -> Void

    @State private var text: String = ""
    @State private var didSubmitCurrentFocus: Bool = false
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 3) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 9.5))
                    .foregroundStyle(.secondary)
                TextField("00:00.0", text: $text)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .frame(width: 54)
                    .focused($isFocused)
                    .onSubmit {
                        didSubmitCurrentFocus = true
                        onCommitText(text)
                        isFocused = false
                    }
                    .onChange(of: isFocused) { _, focused in
                        if focused {
                            didSubmitCurrentFocus = false
                        } else {
                            if !didSubmitCurrentFocus {
                                onCommitText(text)
                            }
                            didSubmitCurrentFocus = false
                            text = VideoEditorState.formatPrecisionTime(seconds)
                        }
                    }
            }
            Spacer(minLength: 2)
            Button { onStep(-0.1) } label: {
                Image(systemName: "minus")
                    .font(.system(size: 9.5, weight: .bold))
                    .frame(width: 19, height: 19)
                    .background(RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(0.08)))
            }
            .buttonStyle(.plain)
            .disabled(!canDecrease)

            Button { onStep(0.1) } label: {
                Image(systemName: "plus")
                    .font(.system(size: 9.5, weight: .bold))
                    .frame(width: 19, height: 19)
                    .background(RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(0.08)))
            }
            .buttonStyle(.plain)
            .disabled(!canIncrease)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.05)))
        .onAppear {
            text = VideoEditorState.formatPrecisionTime(seconds)
        }
        .onChange(of: seconds) { _, newVal in
            if !isFocused {
                text = VideoEditorState.formatPrecisionTime(newVal)
            }
        }
    }
}
