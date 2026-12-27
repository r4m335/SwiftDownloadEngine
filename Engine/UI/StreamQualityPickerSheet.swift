#if canImport(SwiftUI)
import SwiftUI

/// Screen presented when a multi-variant stream (HLS or DASH) is detected,
/// enabling the user to choose their preferred resolution (1080p, 720p, 480p, or Audio-Only)
/// before initiating the download.
public struct StreamQualityPickerSheet: View {
    @ObservedObject public var viewModel: BrowserViewModel
    @Environment(\.presentationMode) private var presentationMode

    public init(viewModel: BrowserViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        NavigationView {
            ZStack {
                FilesGlassBackdrop()
                    .ignoresSafeArea()

                VStack(spacing: 0) {
                    if viewModel.isInspectingQualities {
                        loadingView
                    } else if let error = viewModel.qualityInspectionError {
                        errorView(error)
                    } else if viewModel.qualityPickerOptions.isEmpty {
                        emptyView
                    } else {
                        contentView
                    }
                }
            }
            .navigationTitle(L10n.tr("Select Video Quality"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.tr("Cancel")) {
                        viewModel.isShowingQualityPicker = false
                        presentationMode.wrappedValue.dismiss()
                    }
                }
            }
        }
        .modernStackNavigation()
        .modernSheetDetents()
    }

    // MARK: - Subviews

    private var loadingView: some View {
        VStack(spacing: 16) {
            Spacer()
            VStack(spacing: 14) {
                ProgressView()
                    .scaleEffect(1.2)
                Text(L10n.tr("Analyzing Stream Renditions..."))
                    .font(.headline)
                Text(L10n.tr("Fetching manifest and extracting available resolutions."))
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(24)
            .frame(maxWidth: .infinity)
            .modifier(StreamQualityGlassCardModifier())
            .padding(.horizontal, 24)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func errorView(_ message: String) -> some View {
        VStack(spacing: 16) {
            Spacer()
            VStack(spacing: 14) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .scaledFont(size: 40)
                    .foregroundColor(.orange)
                Text(L10n.tr("Quality Discovery Incomplete"))
                    .font(.headline)
                Text(message)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)

                Button {
                    viewModel.confirmQualitySelectionAndDownload()
                } label: {
                    Text(L10n.tr("Download with Default Quality"))
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 11)
                        .background(Color.accentColor, in: Capsule())
                }
                .buttonStyle(.plain)
                .padding(.top, 4)
            }
            .padding(24)
            .frame(maxWidth: .infinity)
            .modifier(StreamQualityGlassCardModifier())
            .padding(.horizontal, 24)
            Spacer()
        }
    }

    private var emptyView: some View {
        VStack(spacing: 16) {
            Spacer()
            VStack(spacing: 14) {
                Image(systemName: "film")
                    .scaledFont(size: 40)
                    .foregroundColor(.secondary)
                Text(L10n.tr("No Specific Renditions Discovered"))
                    .font(.headline)
                Text(L10n.tr("This stream will download at its native standard resolution."))
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)

                Button {
                    viewModel.confirmQualitySelectionAndDownload()
                } label: {
                    Text(L10n.tr("Start Download"))
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 22)
                        .padding(.vertical, 11)
                        .background(Color.accentColor, in: Capsule())
                }
                .buttonStyle(.plain)
            }
            .padding(24)
            .frame(maxWidth: .infinity)
            .modifier(StreamQualityGlassCardModifier())
            .padding(.horizontal, 24)
            Spacer()
        }
    }

    private var contentView: some View {
        ScrollView {
            VStack(spacing: 14) {
                // Card 1: Destination Filename & Stream Info
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 5) {
                        Image(systemName: "doc.fill")
                            .font(.caption2.weight(.bold))
                            .foregroundColor(.accentColor)
                        Text(L10n.tr("DESTINATION FILENAME"))
                            .font(.caption2.weight(.bold))
                            .foregroundColor(.accentColor)
                    }

                    TextField(L10n.tr("Filename"), text: $viewModel.qualityPickerFilename)
                        .font(.subheadline)
                        #if canImport(UIKit)
                        .autocapitalization(.none)
                        #endif
                        .disableAutocorrection(true)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                    if let resource = viewModel.qualityPickerTargetResource {
                        Divider().opacity(0.5)
                        HStack {
                            Text(L10n.tr("Stream Type"))
                                .font(.subheadline)
                            Spacer()
                            Text(resource.url.pathExtension.uppercased())
                                .font(.caption.bold())
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Color.blue.opacity(0.15), in: Capsule())
                                .foregroundColor(.blue)
                        }
                    }

                    Divider().opacity(0.5)

                    HStack {
                        Text(L10n.tr("Category & Folder"))
                            .font(.subheadline)
                        Spacer()
                        let isAudio = viewModel.selectedQualityOption?.isAudioOnly == true
                        HStack(spacing: 4) {
                            Image(systemName: isAudio ? "music.note" : "film")
                            Text(isAudio ? "Audio (Downloads/Music)" : "Videos (Downloads/Videos)")
                        }
                        .font(.caption)
                        .foregroundColor(.secondary)
                    }
                }
                .padding(16)
                .modifier(StreamQualityGlassCardModifier())

                // Card 2: Quality Selection List
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 5) {
                        Image(systemName: "sparkles.tv")
                            .font(.caption2.weight(.bold))
                            .foregroundColor(.purple)
                        Text(L10n.tr("AVAILABLE RESOLUTIONS (%@)", String(describing: viewModel.qualityPickerOptions.count)))
                            .font(.caption2.weight(.bold))
                            .foregroundColor(.purple)
                    }

                    VStack(spacing: 8) {
                        ForEach(viewModel.qualityPickerOptions) { option in
                            let isSelected = viewModel.selectedQualityOption?.id == option.id
                            Button {
                                #if canImport(UIKit)
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                #endif
                                withAnimation(.spring(response: 0.25, dampingFraction: 0.8)) {
                                    viewModel.selectQualityOption(option)
                                }
                            } label: {
                                HStack(spacing: 12) {
                                    // Quality Badge
                                    Text(option.qualityBadge)
                                        .scaledFont(size: 11, weight: .bold)
                                        .foregroundColor(.white)
                                        .frame(width: 58, height: 26)
                                        .background(option.badgeColor, in: RoundedRectangle(cornerRadius: 7, style: .continuous))

                                    // Title & Specs
                                    VStack(alignment: .leading, spacing: 3) {
                                        HStack(spacing: 6) {
                                            Text(option.label)
                                                .scaledFont(size: 15, weight: .semibold)
                                                .foregroundColor(.primary)

                                            if option.isAudioOnly {
                                                Image(systemName: "headphones")
                                                    .font(.caption)
                                                    .foregroundColor(.orange)
                                            }

                                            if option.isLive {
                                                Text(L10n.tr("● LIVE"))
                                                    .scaledFont(size: 10, weight: .bold)
                                                    .foregroundColor(.red)
                                            }
                                        }

                                        HStack(spacing: 6) {
                                            if let res = option.resolutionText {
                                                Text(res)
                                                    .font(.caption2.monospacedDigit())
                                                    .foregroundColor(.secondary)
                                                Text("•")
                                                    .font(.caption2)
                                                    .foregroundColor(.secondary)
                                            }

                                            Text(option.bitrateText)
                                                .font(.caption2.monospacedDigit())
                                                .foregroundColor(.secondary)

                                            if let codec = option.videoCodec {
                                                Text("•")
                                                    .font(.caption2)
                                                    .foregroundColor(.secondary)
                                                Text(codec)
                                                    .font(.caption2)
                                                    .foregroundColor(.secondary)
                                            }

                                            if let size = option.estimatedSizeText {
                                                Text("•")
                                                    .font(.caption2)
                                                    .foregroundColor(.secondary)
                                                Text(size)
                                                    .font(.caption2.monospacedDigit().bold())
                                                    .foregroundColor(.primary)
                                            }
                                        }
                                    }

                                    Spacer()

                                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                        .foregroundColor(isSelected ? .accentColor : .secondary.opacity(0.4))
                                        .scaledFont(size: 20)
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 10)
                                .background(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .fill(isSelected ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.04))
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .stroke(isSelected ? Color.accentColor.opacity(0.45) : Color.primary.opacity(0.06), lineWidth: isSelected ? 1.2 : 0.75)
                                )
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    Text(L10n.tr("Higher resolutions require more storage and bandwidth. Audio-only exports a standalone soundtrack file."))
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                .padding(16)
                .modifier(StreamQualityGlassCardModifier())

                // Confirm Download Action Capsule
                let isLive = viewModel.selectedQualityOption?.isLive == true
                let isDisabled = viewModel.selectedQualityOption == nil && !viewModel.qualityPickerOptions.isEmpty
                Button {
                    viewModel.confirmQualitySelectionAndDownload()
                } label: {
                    HStack(spacing: 8) {
                        Spacer()
                        Image(systemName: isLive ? "record.circle.fill" : "arrow.down.circle.fill")
                            .scaledFont(size: 17, weight: .semibold)
                        Text(downloadButtonTitle)
                            .scaledFont(size: 16, weight: .bold)
                        Spacer()
                    }
                    .foregroundColor(.white)
                    .padding(.vertical, 13)
                    .background(
                        isDisabled
                            ? Color.accentColor.opacity(0.45)
                            : (isLive ? Color.red : Color.accentColor),
                        in: Capsule()
                    )
                }
                .buttonStyle(.plain)
                .disabled(isDisabled)
            }
            .padding(16)
        }
    }

    private var downloadButtonTitle: String {
        if let selected = viewModel.selectedQualityOption {
            if selected.isLive {
                return "Record Live Stream"
            } else if selected.isAudioOnly {
                return "Download Audio Only"
            } else {
                return "Download \(selected.qualityBadge)"
            }
        }
        return "Start Download"
    }
}

private struct StreamQualityGlassCardModifier: ViewModifier {
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        content
            .background(.ultraThinMaterial, in: shape)
            .overlay(
                shape
                    .stroke(Color.primary.opacity(0.08), lineWidth: 0.75)
            )
            .shadow(color: Color.black.opacity(0.08), radius: 10, x: 0, y: 4)
    }
}
#endif

