#if canImport(SwiftUI)
import SwiftUI

#if canImport(WebKit)
import WebKit
#endif

#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif


// MARK: - Browser View (SwiftUI)

/// Native in-app web browser interface integrating address bar, navigation controls, and direct engine download handoff.
public struct BrowserView: View {
    @StateObject public var viewModel: BrowserViewModel
    @FocusState private var isAddressBarFocused: Bool
    @State private var isKeyboardVisible: Bool = false
    @State private var isShowingDiagnosticLogs: Bool = false
    @State private var isShowingBrowserSettings: Bool = false
    @State private var isShowingSitePermissionsSheet: Bool = false
    private let downloadManagerViewModel: DownloadManagerViewModel?
    public var onToolbarCollapsedChanged: ((Bool) -> Void)? = nil

    public init(viewModel: BrowserViewModel) {
        _viewModel = StateObject(wrappedValue: viewModel)
        self.downloadManagerViewModel = nil
    }

    public init(
        downloadDelegate: BrowserDownloadDelegate? = nil,
        onDownloadInitiated: (() -> Void)? = nil,
        onOpenAddDownload: ((URL) -> Void)? = nil,
        onOpenDownloads: (() -> Void)? = nil
    ) {
        _viewModel = StateObject(wrappedValue: BrowserViewModel(
            downloadDelegate: downloadDelegate,
            onDownloadInitiated: onDownloadInitiated,
            onOpenAddDownload: onOpenAddDownload,
            onOpenDownloads: onOpenDownloads,
            sessionStore: BrowserSessionStore(),
            openHomeTabOnLaunch: true
        ))
        self.downloadManagerViewModel = downloadDelegate as? DownloadManagerViewModel
    }

    public init(
        viewModel: DownloadManagerViewModel,
        onDownloadInitiated: (() -> Void)? = nil,
        onOpenAddDownload: ((URL) -> Void)? = nil,
        onOpenDownloads: (() -> Void)? = nil,
        onToolbarCollapsedChanged: ((Bool) -> Void)? = nil
    ) {
        _viewModel = StateObject(wrappedValue: BrowserViewModel(
            downloadDelegate: viewModel,
            onDownloadInitiated: onDownloadInitiated,
            onOpenAddDownload: onOpenAddDownload,
            onOpenDownloads: onOpenDownloads,
            streamingOrchestrator: viewModel.streamingOrchestrator,
            streamingDestinationDirectoryURL: viewModel.downloadsDirectoryURL,
            sessionStore: BrowserSessionStore(),
            openHomeTabOnLaunch: true
        ))
        self.downloadManagerViewModel = viewModel
        self.onToolbarCollapsedChanged = onToolbarCollapsedChanged
    }

    public var body: some View {
        VStack(spacing: 0) {
            // Keep one navigation menu at the top, like a compact browser toolbar.
            if !viewModel.isToolbarCollapsed || isAddressBarFocused || viewModel.currentURL == nil {
                topNavigationToolbar
                    .transition(.move(edge: .top).combined(with: .opacity))
            }

            if viewModel.isLoading {
                ProgressView(value: max(0.05, viewModel.estimatedProgress), total: 1.0)
                    .progressViewStyle(LinearProgressViewStyle(tint: .blue))
                    .frame(height: 2)
            } else {
                Divider()
            }

            // Find in Page Search Bar (Milestone B.3)
            if viewModel.isShowingFindInPage {
                BrowserFindInPageView(
                    query: Binding(
                        get: { viewModel.findInPageQuery },
                        set: { viewModel.updateFindInPageQuery($0) }
                    ),
                    result: viewModel.findInPageResult,
                    onPrevious: { viewModel.findInPagePrevious() },
                    onNext: { viewModel.findInPageNext() },
                    onDone: { viewModel.closeFindInPage() }
                )
                .transition(.move(edge: .top).combined(with: .opacity))
            }

            // Reader Mode Feedback Banner (Milestone B.3)
            if let banner = viewModel.readerFeedbackBanner {
                HStack(spacing: 8) {
                    Image(systemName: "info.circle")
                    Text(banner)
                        .font(.caption)
                    Spacer()
                    Button(L10n.tr("Dismiss")) {
                        viewModel.readerFeedbackBanner = nil
                    }
                    .font(.caption.bold())
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(Color.orange.opacity(0.18))
                .foregroundColor(.primary)
            }

            if hasActiveWebPage,
               let formKind = viewModel.detectedFormKind,
               (!viewModel.autoFillMatchedCredentials.isEmpty || formKind == .registration) {
                BrowserAutoFillBannerView(viewModel: viewModel, formKind: formKind)
            }

            if hasActiveWebPage, let prompt = viewModel.translationPrompt, !viewModel.isPageTranslated {
                BrowserTranslationPromptBanner(
                    prompt: prompt,
                    onTranslate: {
                        Task { @MainActor in await viewModel.translateCurrentPage() }
                    },
                    onDismiss: { viewModel.dismissTranslationPrompt() },
                    onNeverTranslateLanguage: { viewModel.neverTranslatePromptedLanguage() }
                )
            } else if hasActiveWebPage,
                        !viewModel.translationManager.isToolbarDismissed &&
                        (viewModel.isPageTranslated || viewModel.isTranslatingPage || viewModel.translationErrorMessage != nil) {
                BrowserTranslationToolbar(
                    manager: viewModel.translationManager,
                    currentHost: viewModel.currentURL?.host,
                    isIncognito: viewModel.isCurrentTabIncognito,
                    onShowOriginal: {
                        Task { @MainActor in await viewModel.restoreOriginalPage() }
                    },
                    onTranslateAgain: {
                        Task { @MainActor in await viewModel.translateCurrentPage() }
                    },
                    onOpenSettings: {
                        viewModel.isShowingTranslationSettings = true
                    }
                )
            }

            // Main View Area: PDF Tab, Home Screen, Error Screen, or Active Web View
            ZStack {
                if let pdfTab = viewModel.activePDFTab, let pdfURL = pdfTab.pdfDocumentURL {
                    BrowserPDFPreviewView(
                        pdfURL: pdfURL,
                        title: pdfTab.displayName,
                        initialPage: pdfTab.resolvedPDFPage,
                        initialZoomScale: pdfTab.pdfZoomScale,
                        onReadingPositionChanged: { page, zoom in
                            viewModel.updatePDFTabReadingPosition(
                                tabID: pdfTab.id,
                                page: page,
                                zoomScale: zoom
                            )
                        }
                    )
                    .id(pdfTab.id)
                } else if viewModel.currentURL == nil {
                    BrowserHomeView(viewModel: viewModel)
                } else if let error = viewModel.errorMessage {
                    BrowserErrorView(error: error, onRetry: {
                        viewModel.reload()
                    }, onHome: {
                        viewModel.goHome()
                    })
                } else {
                    #if canImport(WebKit)
                    if let activeTabID = viewModel.activeTabID {
                        PlatformWebView(viewModel: viewModel, tabID: activeTabID)
                            .id(activeTabID)
                    } else {
                        BrowserHomeView(viewModel: viewModel)
                    }
                    #else
                    Text(L10n.tr("WebKit is not supported in this environment."))
                        .foregroundColor(.secondary)
                    #endif
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .coordinateSpace(name: "browserContent")

        }
        .sheet(isPresented: $viewModel.isShowingDownloadSheet) {
            UniversalDownloadPreparationView(
                request: viewModel.makeDownloadPreparationRequest(),
                existingTransfers: viewModel.downloadDelegate?.unifiedTransfersList ?? [],
                onPreview: { route, request in
                    viewModel.previewPreparedDownload(route: route, request: request)
                },
                onOpenInBrowser: { url, _ in
                    // Open in a new in-app browser tab with one-shot download bypass,
                    // preserving incognito context and never handing off to Safari.
                    _ = viewModel.openPreparedURLInNewTab(url)
                    viewModel.isShowingDownloadSheet = false
                },
                onConfirmDownload: { request in
                    try await viewModel.confirmPreparedDownload(request)
                },
                onViewExistingDownload: { _ in
                    viewModel.onOpenDownloads?()
                },
                onOpenExistingFile: { _ in
                    viewModel.onOpenDownloads?()
                },
                onRetryExistingDownload: { transferID in
                    try await viewModel.retryPreparedDownload(transferID: transferID)
                }
            )
            #if os(iOS)
            .fullScreenCover(item: $viewModel.previewPlayerSource) { wrapped in
                LIDPlayerView(source: wrapped.source) {
                    viewModel.previewPlayerSource = nil
                }
            }
            #else
            .sheet(item: $viewModel.previewPlayerSource) { wrapped in
                LIDPlayerView(source: wrapped.source) {
                    viewModel.previewPlayerSource = nil
                }
            }
            #endif
            .sheet(item: $viewModel.previewWebItem) { item in
                DownloadWebPreviewSheet(item: item) {
                    viewModel.previewWebItem = nil
                }
            }
        }
        .sheet(isPresented: $viewModel.isShowingShieldSheet) {
            BrowserShieldSheet(viewModel: viewModel)
        }
        .sheet(isPresented: $isShowingSitePermissionsSheet) {
            BrowserSitePermissionsSheet(viewModel: viewModel)
        }
        .sheet(item: $viewModel.redirectPrompt) { prompt in
            BrowserRedirectSheet(viewModel: viewModel, prompt: prompt)
        }
        .sheet(isPresented: $viewModel.isShowingTabSwitcher) {
            BrowserTabSwitcherView(viewModel: viewModel)
                .interactiveDismissDisabled(true)
        }
        .sheet(isPresented: $viewModel.isShowingBookmarksAndHistory) {
            BrowserBookmarksAndHistoryView(viewModel: viewModel)
        }
        .modifier(BrowserPasswordSheetsModifier(viewModel: viewModel))
        .sheet(isPresented: $viewModel.isShowingClearDataSheet) {
            BrowserClearDataSheet(viewModel: viewModel)
        }
        .sheet(isPresented: $viewModel.isShowingReaderMode) {
            if let article = viewModel.readerArticle {
                BrowserReaderView(
                    article: article,
                    settings: $viewModel.readerSettings,
                    onDismiss: {
                        viewModel.closeReaderMode()
                    },
                    onShare: {
                        viewModel.shareCurrentPage()
                    },
                    onSaveAsPDF: {
                        viewModel.closeReaderMode()
                        viewModel.showPDFExport(preferReaderMode: true)
                    }
                )
            }
        }
        .sheet(isPresented: $viewModel.isShowingShareSheet) {
            BrowserShareSheet(items: viewModel.shareItems)
        }
        .onReceive(NotificationCenter.default.publisher(for: .sdeOpenPDFInBrowserTab)) { notification in
            guard let pdfURL = notification.userInfo?["url"] as? URL else { return }
            let title = notification.userInfo?["title"] as? String
            let entryID = notification.userInfo?["libraryEntryID"] as? UUID
            let page = notification.userInfo?["initialPage"] as? Int ?? 1
            let zoom = notification.userInfo?["initialZoomScale"] as? Double
            viewModel.openPDFTab(
                url: pdfURL,
                title: title,
                libraryEntryID: entryID,
                initialPage: page,
                initialZoomScale: zoom
            )
        }
        .sheet(isPresented: $viewModel.isShowingSearchEngineManager) {
            SearchEngineManagementView {
                viewModel.reloadSettings()
            }
        }
        .sheet(isPresented: $isShowingDiagnosticLogs) {
            DiagnosticLogView(configuration: viewModel.activeEngineConfiguration)
        }
        .sheet(isPresented: $isShowingBrowserSettings, onDismiss: {
            viewModel.reloadSettings()
        }) {
            if let manager = downloadManagerViewModel {
                NavigationView {
                    BrowserSettingsView(viewModel: manager)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button(L10n.tr("Done")) {
                                    isShowingBrowserSettings = false
                                }
                            }
                        }
                }
            }
        }
        .background {
            ZStack {
                Color.clear
                    .alert(item: $viewModel.certificateWarningPrompt) { prompt in
                        Alert(
                            title: Text(L10n.tr("Security Warning")),
                            message: Text(prompt.message),
                            primaryButton: .destructive(Text(L10n.tr("Proceed Anyway"))) {
                                prompt.onProceed()
                            },
                            secondaryButton: .cancel(Text(L10n.tr("Go Back (Safe)"))) {
                                prompt.onCancel()
                            }
                        )
                    }
                Color.clear
                    .alert(item: $viewModel.suspiciousDownloadPrompt) { prompt in
                        Alert(
                            title: Text(L10n.tr("Dangerous Download Warning")),
                            message: Text(prompt.warning.warningMessage),
                            primaryButton: .destructive(Text(L10n.tr("Download Anyway"))) {
                                prompt.onProceed()
                            },
                            secondaryButton: .cancel(Text(L10n.tr("Cancel"))) {
                                prompt.onCancel()
                            }
                        )
                    }
                Color.clear
                    .alert(item: $viewModel.permissionPrompt) { prompt in
                        Alert(
                            title: Text(L10n.tr("Permission Request")),
                            message: Text(L10n.tr("'%@' wants access to your %@.", String(describing: prompt.host), String(describing: prompt.type.rawValue.capitalized))),
                            primaryButton: .default(Text(L10n.tr("Allow"))) {
                                prompt.onDecision(.grant)
                            },
                            secondaryButton: .cancel(Text(L10n.tr("Deny"))) {
                                prompt.onDecision(.deny)
                            }
                        )
                    }
                Color.clear
                    .alert(
                        L10n.tr("External App"),
                        isPresented: Binding(
                            get: { viewModel.externalAppAlertMessage != nil },
                            set: { if !$0 { viewModel.externalAppAlertMessage = nil } }
                        )
                    ) {
                        Button(L10n.tr("OK"), role: .cancel) {
                            viewModel.externalAppAlertMessage = nil
                        }
                    } message: {
                        Text(viewModel.externalAppAlertMessage ?? "")
                    }
            }
        }
        .overlay(alignment: .bottom) {
            if (!viewModel.isToolbarCollapsed && !isKeyboardVisible) || isAddressBarFocused || viewModel.currentURL == nil {
                addressBarHeader
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .padding(.bottom, isAddressBarFocused ? 8 : 70)
            }
        }
        .animation(.spring(response: 0.28, dampingFraction: 0.86), value: viewModel.isToolbarCollapsed)
        .animation(.easeOut(duration: 0.18), value: isKeyboardVisible)
        #if canImport(UIKit)
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            isKeyboardVisible = true
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            isKeyboardVisible = false
        }
        #endif
        .onChange(of: viewModel.isToolbarCollapsed) { collapsed in
            onToolbarCollapsedChanged?(collapsed)
        }
        #if os(iOS)
        .background(
            BrowserRightEdgeTabSwitcherGestureHost(viewModel: viewModel)
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
        )
        #endif
        .onDisappear {
            viewModel.setToolbarCollapsed(false)
        }
        .onReceive(NotificationCenter.default.publisher(for: .sdeBrowserTabRetapped)) { _ in
            withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                if viewModel.isToolbarCollapsed {
                    viewModel.setToolbarCollapsed(false)
                } else {
                    isAddressBarFocused = true
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .sdeBrowserWebsiteDisplaySettingsChanged)) { _ in
            viewModel.applyCurrentWebsiteDisplayModesToOpenTabs()
        }
        .overlay(alignment: .top) {
            VStack(spacing: 8) {
                #if !APP_STORE
                if viewModel.isCapturingMSE {
                    HStack(spacing: 8) {
                        ProgressView()
                            .scaleEffect(0.8)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L10n.tr("Capturing MediaSource stream..."))
                                .font(.caption.bold())
                                .foregroundColor(.primary)
                            if let snapshot = viewModel.mseCaptureSnapshot {
                                Text(L10n.tr("%@ captured (%@ segments)", String(describing: ByteCountFormatter.string(fromByteCount: snapshot.bytesCaptured, countStyle: .file)), String(describing: snapshot.segmentCount)))
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                            }
                        }
                        Spacer()
                        Button {
                            viewModel.stopMSECapture()
                        } label: {
                            Text(L10n.tr("Save"))
                                .font(.caption.bold())
                                .foregroundColor(.white)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .background(Color.blue)
                                .cornerRadius(6)
                        }
                        Button {
                            viewModel.cancelMSECapture()
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundColor(.secondary)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    #if canImport(UIKit)
                    .background(RoundedRectangle(cornerRadius: 12).fill(Color(UIColor.secondarySystemBackground)))
                    #else
                    .background(RoundedRectangle(cornerRadius: 12).fill(Color.secondary.opacity(0.2)))
                    #endif
                    .shadow(radius: 4)
                    .padding(.horizontal, 16)
                    .transition(.move(edge: .top).combined(with: .opacity))
                }

                if viewModel.isCapturingBlob {
                    HStack(spacing: 8) {
                        ProgressView()
                            .scaleEffect(0.8)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L10n.tr("Exporting in-memory Blob..."))
                                .font(.caption.bold())
                                .foregroundColor(.primary)
                            if let snapshot = viewModel.blobCaptureSnapshot {
                                Text(L10n.tr("%@ written", String(describing: ByteCountFormatter.string(fromByteCount: snapshot.bytesWritten, countStyle: .file))))
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                            }
                        }
                        Spacer()
                        Button {
                            viewModel.cancelBlobCapture()
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundColor(.secondary)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    #if canImport(UIKit)
                    .background(RoundedRectangle(cornerRadius: 12).fill(Color(UIColor.secondarySystemBackground)))
                    #else
                    .background(RoundedRectangle(cornerRadius: 12).fill(Color.secondary.opacity(0.2)))
                    #endif
                    .shadow(radius: 4)
                    .padding(.horizontal, 16)
                    .transition(.move(edge: .top).combined(with: .opacity))
                }
                #endif

                if let notification = viewModel.downloadSuccessNotification {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundColor(.green)
                        Text(notification)
                            .font(.subheadline)
                            .foregroundColor(.primary)
                        Spacer()
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    #if canImport(UIKit)
                    .background(RoundedRectangle(cornerRadius: 12).fill(Color(UIColor.secondarySystemBackground)))
                    #else
                    .background(RoundedRectangle(cornerRadius: 12).fill(Color.secondary.opacity(0.2)))
                    #endif
                    .shadow(radius: 4)
                    .padding(.horizontal, 16)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .onAppear {
                        Task { @MainActor in
            do { try await Task.sleep(nanoseconds: 4000000000) } catch { return }
                            withAnimation { viewModel.downloadSuccessNotification = nil }
                        }
                    }
                }
                if let error = viewModel.blobCaptureErrorMessage ?? viewModel.mseCaptureErrorMessage ?? viewModel.streamingErrorMessage {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundColor(.red)
                        Text(error)
                            .font(.subheadline)
                            .foregroundColor(.primary)
                        Spacer()
                        Button {
                            isShowingDiagnosticLogs = true
                        } label: {
                            Text(L10n.tr("Logs"))
                                .font(.caption.bold())
                                .foregroundColor(.blue)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(Color.blue.opacity(0.12))
                                .cornerRadius(6)
                        }
                        Button {
                            withAnimation {
                                viewModel.blobCaptureErrorMessage = nil
                                viewModel.mseCaptureErrorMessage = nil
                                viewModel.streamingErrorMessage = nil
                            }
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundColor(.secondary)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    #if canImport(UIKit)
                    .background(RoundedRectangle(cornerRadius: 12).fill(Color(UIColor.secondarySystemBackground)))
                    #else
                    .background(RoundedRectangle(cornerRadius: 12).fill(Color.secondary.opacity(0.2)))
                    #endif
                    .shadow(radius: 4)
                    .padding(.horizontal, 16)
                    .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .padding(.top, 8)
            .animation(.easeInOut, value: viewModel.downloadSuccessNotification)
            .animation(.easeInOut, value: viewModel.blobCaptureErrorMessage)
            .animation(.easeInOut, value: viewModel.mseCaptureErrorMessage)
            .animation(.easeInOut, value: viewModel.streamingErrorMessage)
            .animation(.easeInOut, value: viewModel.isCapturingMSE)
            .animation(.easeInOut, value: viewModel.isCapturingBlob)
        }
        #if canImport(UIKit)
        .background(Color(UIColor.systemBackground))
        #endif
        .onAppear {
            viewModel.reloadSettings()
        }
    }

    var hasActiveWebPage: Bool {
        guard viewModel.activeTabID != nil,
              let scheme = viewModel.currentURL?.scheme?.lowercased() else { return false }
        return scheme == "http" || scheme == "https"
    }

    var isModalPresented: Bool {
        viewModel.isShowingDownloadSheet ||
        viewModel.isShowingShieldSheet ||
        isShowingSitePermissionsSheet ||
        viewModel.isShowingReaderMode ||
        viewModel.isShowingShareSheet ||
        viewModel.redirectPrompt != nil ||
        viewModel.isShowingTabSwitcher
    }

    var hasCurrentSitePermissions: Bool {
        guard viewModel.currentURL != nil else { return false }
        return !viewModel.sitePermissionsStore.entries(for: viewModel.currentDomainDisplayName).isEmpty
    }

    var shieldIconName: String {
        if !viewModel.isAdBlockerEnabled {
            return "shield.slash"
        }
        if viewModel.isCurrentSiteWhitelisted {
            return "shield.slash.fill"
        }
        return "shield.checkered"
    }

    var shieldIconColor: Color {
        if !viewModel.hasAnyGlobalShieldEnabled {
            return .secondary
        }
        if viewModel.isCurrentSiteWhitelisted {
            return .orange
        }
        return .blue
    }

    // MARK: - Address Bar Header

    var addressBarHeader: some View {
        VStack(spacing: 4) {
            // Show Quick Search Engine Switcher only when editing or on start page
            if isAddressBarFocused || viewModel.currentURL == nil {
                searchEngineQuickSwitcher
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }

            HStack(spacing: 8) {
                // Address Bar Capsule
                HStack(spacing: 6) {
                // Shield Protection Button
                Button {
                    viewModel.isShowingShieldSheet = true
                } label: {
                    Image(systemName: shieldIconName)
                        .scaledFont(size: 13, weight: .semibold)
                        .foregroundColor(shieldIconColor)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Content Shields")

                // Site Permissions / Customization Button
                if viewModel.currentURL != nil && !isAddressBarFocused {
                    Button {
                        isShowingSitePermissionsSheet = true
                    } label: {
                        Image(systemName: "slider.horizontal.3")
                            .scaledFont(size: 13, weight: .semibold)
                            .foregroundColor(hasCurrentSitePermissions ? .accentColor : .secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Site Permissions")
                }

                // Incognito Private Indicator (Phase 3 Milestone 3.4)
                if viewModel.isCurrentTabIncognito {
                    Image(systemName: "eyeglasses")
                        .scaledFont(size: 11, weight: .bold)
                        .foregroundColor(.purple)
                        .padding(4)
                        .background(Color.purple.opacity(0.15))
                        .clipShape(Circle())
                        .accessibilityLabel(L10n.tr("Private"))
                }

                // Security / Search Icon
                if let url = viewModel.currentURL {
                    if url.scheme?.lowercased() == "https" {
                        Image(systemName: "lock.fill")
                            .scaledFont(size: 12)
                            .foregroundColor(.green)
                    } else {
                        Image(systemName: "lock.slash.fill")
                            .scaledFont(size: 12)
                            .foregroundColor(.orange)
                    }
                } else {
                    Image(systemName: "magnifyingglass")
                        .scaledFont(size: 12)
                        .foregroundColor(.secondary)
                }

                TextField(L10n.tr("Search or enter website address"), text: $viewModel.urlInputText)
                    #if canImport(UIKit)
                    .keyboardType(.webSearch)
                    .autocapitalization(.none)
                    #endif
                    .disableAutocorrection(true)
                    .focused($isAddressBarFocused)
                    .onSubmit {
                        viewModel.navigate(to: viewModel.urlInputText)
                        isAddressBarFocused = false
                    }

                if isAddressBarFocused && !viewModel.urlInputText.isEmpty {
                    Button {
                        viewModel.urlInputText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundColor(.secondary)
                    }
                    .accessibilityLabel("Clear search bar")
                } else if viewModel.isLoading {
                    Button {
                        viewModel.stopLoading()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundColor(.secondary)
                    }
                    .accessibilityLabel("Stop loading")
                } else if !viewModel.urlInputText.isEmpty {
                    Button {
                        viewModel.urlInputText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundColor(.secondary)
                    }
                    .accessibilityLabel("Clear search bar")
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .liquidGlassCapsule()

            if isAddressBarFocused {
                Button(L10n.tr("Go")) {
                    viewModel.navigate(to: viewModel.urlInputText)
                    isAddressBarFocused = false
                }
                .font(.body.weight(.semibold))
            }
        }
        }
        .padding(.horizontal, 12)
        .padding(.top, 4)
        .padding(.bottom, 4)
    }

    var searchEngineQuickSwitcher: some View {
        HStack {
            Menu {
                Section(L10n.tr("Search Engines")) {
                    ForEach(BrowserSearchEngine.allCases) { engine in
                        Button {
                            viewModel.setSearchEngine(id: engine.rawValue)
                        } label: {
                            if viewModel.activeSearchEngineID == engine.rawValue {
                                Label(engine.displayName, systemImage: "checkmark")
                            } else {
                                Text(engine.displayName)
                            }
                        }
                    }
                    ForEach(viewModel.customSearchEngines) { custom in
                        Button {
                            viewModel.setSearchEngine(id: custom.id)
                        } label: {
                            if viewModel.activeSearchEngineID == custom.id {
                                Label(custom.name, systemImage: "checkmark")
                            } else {
                                Text(custom.name)
                            }
                        }
                    }
                }

                Divider()

                Button {
                    viewModel.isShowingSearchEngineManager = true
                } label: {
                    Label(L10n.tr("Manage Search Engines..."), systemImage: "gearshape")
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "magnifyingglass")
                        .scaledFont(size: 10, weight: .semibold)
                    Text(viewModel.currentSearchEngineName)
                        .scaledFont(size: 11, weight: .semibold)
                    Image(systemName: "chevron.up.chevron.down")
                        .scaledFont(size: 9, weight: .bold)
                }
                .foregroundColor(.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(
                    Capsule()
                        .stroke(Color.primary.opacity(0.14), lineWidth: 0.75)
                )
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Active search engine: \(viewModel.currentSearchEngineName). Tap to switch.")

            Spacer()
        }
    }

    // MARK: - Top Navigation Toolbar

    var topNavigationToolbar: some View {
        HStack(spacing: 0) {
            // Back Button
            Button {
                viewModel.goBack()
            } label: {
                VStack(spacing: 3) {
                    Image(systemName: "chevron.backward")
                        .scaledFont(size: 16, weight: .medium)
                        .frame(height: 18)
                    Text(L10n.tr("Back"))
                        .scaledFont(size: 10, weight: .medium)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, minHeight: 38)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundColor(viewModel.canGoBack ? .primary : .secondary.opacity(0.45))
            .accessibilityLabel(L10n.tr("Back"))
            .disabled(!viewModel.canGoBack)

            // Forward Button
            Button {
                viewModel.goForward()
            } label: {
                VStack(spacing: 3) {
                    Image(systemName: "chevron.forward")
                        .scaledFont(size: 16, weight: .medium)
                        .frame(height: 18)
                    Text(L10n.tr("Forward"))
                        .scaledFont(size: 10, weight: .medium)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, minHeight: 38)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundColor(viewModel.canGoForward ? .primary : .secondary.opacity(0.45))
            .accessibilityLabel(L10n.tr("Forward"))
            .disabled(!viewModel.canGoForward)

            // Home Button
            Button {
                viewModel.goHome()
            } label: {
                VStack(spacing: 3) {
                    Image(systemName: "house.fill")
                        .scaledFont(size: 16, weight: .medium)
                        .frame(height: 18)
                    Text(L10n.tr("Home"))
                        .scaledFont(size: 10, weight: .medium)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, minHeight: 38)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundColor(.primary)
            .accessibilityLabel(L10n.tr("Home"))

            // Tab overview button with live count badge
            Button {
                viewModel.showTabSwitcher()
            } label: {
                VStack(spacing: 3) {
                    if viewModel.tabs.isEmpty {
                        Image(systemName: "square.on.square")
                            .scaledFont(size: 16, weight: .medium)
                    } else {
                        ZStack {
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .stroke(lineWidth: 1.5)
                                .frame(width: 17, height: 17)
                            Text("\(viewModel.tabs.count)")
                                .scaledFont(size: viewModel.tabs.count >= 100 ? 7.5 : 10, weight: .bold)
                                .minimumScaleFactor(0.6)
                        }
                        .frame(height: 18)
                    }
                    Text(L10n.tr("Tabs"))
                        .scaledFont(size: 10, weight: .medium)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, minHeight: 38)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundColor(viewModel.tabs.isEmpty ? .secondary.opacity(0.45) : .primary)
            .accessibilityLabel(L10n.tr("Tabs (%d open)", viewModel.tabs.count))
            .disabled(viewModel.tabs.isEmpty)

            // Dynamic Reload / Stop Button
            Button {
                if viewModel.isLoading {
                    viewModel.stopLoading()
                } else {
                    viewModel.reload()
                }
            } label: {
                VStack(spacing: 3) {
                    Image(systemName: viewModel.isLoading ? "xmark" : "arrow.clockwise")
                        .scaledFont(size: 16, weight: .medium)
                        .frame(height: 18)
                    Text(viewModel.isLoading ? L10n.tr("Stop") : L10n.tr("Reload"))
                        .scaledFont(size: 10, weight: .medium)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, minHeight: 38)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundColor((viewModel.currentURL == nil && !viewModel.isLoading) ? .secondary.opacity(0.45) : .primary)
            .accessibilityLabel(viewModel.isLoading ? L10n.tr("Stop") : L10n.tr("Reload"))
            .disabled(viewModel.currentURL == nil && !viewModel.isLoading)

            // Vertical Three-Dot (⋮) Overflow Menu
            overflowMenu
                .frame(maxWidth: .infinity, minHeight: 38)
        }
        .foregroundColor(.primary)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .liquidGlassCapsule()
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    // MARK: - Overflow Menu (⋮)

    @ViewBuilder
    var overflowMenu: some View {
        BrowserOverflowMenu(
            isDesktopMode: viewModel.isCurrentTabDesktopMode,
            isWebsiteDisplayPreferenceExplicit: viewModel.isCurrentWebsiteDisplayPreferenceExplicit,
            canClearWebsiteDisplayPreference: viewModel.canClearCurrentWebsiteDisplayPreference,
            websiteDisplayPreferenceDescription: viewModel.currentWebsiteDisplayPreferenceDescription,
            websiteDisplayPreferenceResetTitle: viewModel.currentWebsiteDisplayPreferenceResetTitle,
            isWhitelisted: viewModel.isCurrentSiteWhitelisted,
            hasURL: viewModel.currentWebsiteDomain != nil,
            onSetWebsiteDesktopMode: { viewModel.setWebsiteDisplayMode(isDesktop: $0) },
            onClearWebsiteDisplayPreference: { viewModel.clearWebsiteDisplayPreference() },
            onShowBookmarksAndHistory: { viewModel.showBookmarksAndHistory() },
            onShowPasswords: { viewModel.showPasswordVault() },
            onShowFormAutofill: { viewModel.showFormAutofill() },
            onShowReadingList: { viewModel.showReadingList() },
            onAddToReadingList: { viewModel.addCurrentPageToReadingList() },
            onShowQRScanner: { viewModel.showQRScanner() },
            onSaveAsPDF: { viewModel.showPDFExport(preferReaderMode: false) },
            onToggleTranslate: {
                Task { @MainActor in
                    if viewModel.isPageTranslated {
                        await viewModel.restoreOriginalPage()
                    } else {
                        await viewModel.translateCurrentPage()
                    }
                }
            },
            isPageTranslated: viewModel.isPageTranslated,
            onShowShieldSheet: { viewModel.isShowingShieldSheet = true },
            onToggleReaderMode: { viewModel.toggleReaderMode() },
            onOpenFindInPage: { viewModel.openFindInPage() },
            onShareCurrentPage: { viewModel.shareCurrentPage() },
            onOpenInExternalApp: { viewModel.openCurrentPageInExternalApp() },
            onShowBrowserSettings: downloadManagerViewModel != nil ? { isShowingBrowserSettings = true } : nil
        )
        .equatable()
    }
}

struct BrowserOverflowMenu: View, Equatable {
    let isDesktopMode: Bool
    let isWebsiteDisplayPreferenceExplicit: Bool
    let canClearWebsiteDisplayPreference: Bool
    let websiteDisplayPreferenceDescription: String
    let websiteDisplayPreferenceResetTitle: String
    let isWhitelisted: Bool
    let hasURL: Bool
    let onSetWebsiteDesktopMode: (Bool) -> Void
    let onClearWebsiteDisplayPreference: () -> Void
    let onShowBookmarksAndHistory: () -> Void
    let onShowPasswords: () -> Void
    let onShowFormAutofill: () -> Void
    let onShowReadingList: () -> Void
    let onAddToReadingList: () -> Void
    let onShowQRScanner: () -> Void
    let onSaveAsPDF: () -> Void
    let onToggleTranslate: () -> Void
    let isPageTranslated: Bool
    let onShowShieldSheet: () -> Void
    let onToggleReaderMode: () -> Void
    let onOpenFindInPage: () -> Void
    let onShareCurrentPage: () -> Void
    let onOpenInExternalApp: () -> Void
    var onShowBrowserSettings: (() -> Void)? = nil

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.isDesktopMode == rhs.isDesktopMode &&
        lhs.isWebsiteDisplayPreferenceExplicit == rhs.isWebsiteDisplayPreferenceExplicit &&
        lhs.canClearWebsiteDisplayPreference == rhs.canClearWebsiteDisplayPreference &&
        lhs.websiteDisplayPreferenceDescription == rhs.websiteDisplayPreferenceDescription &&
        lhs.websiteDisplayPreferenceResetTitle == rhs.websiteDisplayPreferenceResetTitle &&
        lhs.isWhitelisted == rhs.isWhitelisted &&
        lhs.hasURL == rhs.hasURL &&
        lhs.isPageTranslated == rhs.isPageTranslated
    }

    var body: some View {
        Menu {
            Toggle(
                isOn: Binding(
                    get: { isDesktopMode },
                    set: onSetWebsiteDesktopMode
                )
            ) {
                VStack(alignment: .leading, spacing: 2) {
                    Label(L10n.tr("Desktop Website"), systemImage: "desktopcomputer")
                    Text(websiteDisplayPreferenceDescription)
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
            .disabled(!hasURL)
            if canClearWebsiteDisplayPreference {
                Button(action: onClearWebsiteDisplayPreference) {
                    Label(websiteDisplayPreferenceResetTitle, systemImage: "arrow.uturn.backward")
                }
            }

            // Bookmarks & History
            Button(action: onShowBookmarksAndHistory) {
                Label(L10n.tr("Bookmarks & History"), systemImage: "book")
            }

            // Reading List
            Button(action: onShowReadingList) {
                Label("Reading List", systemImage: "eyeglasses")
            }

            Button(action: onAddToReadingList) {
                Label("Add to Reading List", systemImage: "plus.square.on.square")
            }
            .disabled(!hasURL)

            Button(action: onShowQRScanner) {
                Label("Scan QR Code", systemImage: "qrcode.viewfinder")
            }

            Button(action: onSaveAsPDF) {
                Label("Save as PDF", systemImage: "doc.richtext")
            }
            .disabled(!hasURL)

            // Passwords Vault
            Button(action: onShowPasswords) {
                Label("Passwords", systemImage: "key.fill")
            }

            // Form AutoFill
            Button(action: onShowFormAutofill) {
                Label("Form AutoFill", systemImage: "rectangle.and.pencil.and.ellipsis")
            }

            // Website Translation
            Button(action: onToggleTranslate) {
                Label(
                    isPageTranslated ? "Show Original Page" : "Translate to English",
                    systemImage: "translate"
                )
            }
            .disabled(!hasURL)

            // Content Shields (Milestone B.2)
            Button(action: onShowShieldSheet) {
                Label(
                    "Content Shields",
                    systemImage: isWhitelisted ? "shield.slash" : "shield.checkered"
                )
            }

            // Safari-Style Reader Mode (Milestone B.3)
            Button(action: onToggleReaderMode) {
                Label(L10n.tr("Reader Mode"), systemImage: "doc.plaintext")
            }
            .disabled(!hasURL)

            // Find in Page (Milestone B.3)
            Button(action: onOpenFindInPage) {
                Label(L10n.tr("Find in Page"), systemImage: "magnifyingglass")
            }
            .disabled(!hasURL)

            // Webpage Sharing (Milestone B.3)
            Button(action: onShareCurrentPage) {
                Label(L10n.tr("Share Webpage..."), systemImage: "square.and.arrow.up")
            }
            .disabled(!hasURL)

            // Manual External App Handoff
            Button(action: onOpenInExternalApp) {
                Label(L10n.tr("Open in External App"), systemImage: "arrow.up.forward.app")
            }
            .disabled(!hasURL)

            if let onShowBrowserSettings {
                Divider()
                Button(action: onShowBrowserSettings) {
                    Label(L10n.tr("Browser Settings"), systemImage: "gearshape")
                }
            }
        } label: {
            Image(systemName: "ellipsis")
                .rotationEffect(.degrees(90))
                .scaledFont(size: 17, weight: .medium)
                .frame(maxWidth: .infinity, minHeight: 38)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("More Options")
    }
}

private struct BrowserAutoFillBannerView: View {
    @ObservedObject var viewModel: BrowserViewModel
    let formKind: BrowserDetectedFormKind

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "key.fill")
                .scaledFont(size: 13, weight: .semibold)
                .foregroundColor(.accentColor)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(viewModel.autoFillMatchedCredentials) { cred in
                        Button {
                            Task { @MainActor in
                                _ = await viewModel.fillAutoFillCredential(cred)
                            }
                        } label: {
                            Text("Fill \(cred.username)")
                                .font(.caption.weight(.semibold))
                                .foregroundColor(.primary)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(Color.accentColor.opacity(0.18), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                    if formKind == .registration {
                        Button {
                            viewModel.isShowingPasswordGeneratorSheet = true
                        } label: {
                            Label("Generate Strong Password", systemImage: "wand.and.stars")
                                .font(.caption.weight(.semibold))
                                .foregroundColor(.primary)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(Color.green.opacity(0.18), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            Button {
                viewModel.autoFillCoordinator.dismissDetectedForm(tabID: viewModel.activeTabID)
                viewModel.syncAutoFillState()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .scaledFont(size: 18)
                    .foregroundColor(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss autofill prompt")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .liquidGlassCapsule()
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
    }
}

private struct BrowserPasswordSheetsModifier: ViewModifier {
    @ObservedObject var viewModel: BrowserViewModel

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $viewModel.isShowingPasswordVault) {
                BrowserPasswordVaultView(passwordManager: viewModel.passwordManager) { url in
                    viewModel.load(url: url)
                }
            }
            .sheet(isPresented: $viewModel.isShowingPasswordGeneratorSheet) {
                BrowserPasswordGeneratorView(passwordManager: viewModel.passwordManager) { generated in
                    Task { @MainActor in
                        _ = await viewModel.fillGeneratedPassword(generated)
                    }
                }
            }
            .sheet(isPresented: $viewModel.isShowingFormAutofillSheet) {
                BrowserFormAutofillSheet(
                    manager: viewModel.formAutofillManager,
                    isIncognito: viewModel.isCurrentTabIncognito,
                    onScan: {
                        await viewModel.scanCurrentFormForAutofill()
                    },
                    onFillSelected: {
                        await viewModel.fillSelectedFormFields()
                    }
                )
            }
            .sheet(isPresented: $viewModel.isShowingTranslationSettings) {
                BrowserTranslationSettingsSheet(
                    manager: viewModel.translationManager,
                    isIncognito: viewModel.isCurrentTabIncognito
                )
            }
            .background(
                BrowserTranslationPromptsHost(manager: viewModel.translationManager) {
                    Task { @MainActor in await viewModel.translateCurrentPage() }
                }
            )
            .sheet(isPresented: $viewModel.isShowingReadingList) {
                BrowserReadingListView(
                    manager: viewModel.readingListManager,
                    onOpenOnline: { item in
                        viewModel.readingListManager.markOpened(url: item.url)
                        viewModel.load(url: item.url)
                    },
                    onOpenOfflineReader: { item, article in
                        viewModel.openReadingListOfflineArticle(item, article: article)
                    },
                    onShare: { item in
                        viewModel.shareItems = [item.url]
                        viewModel.isShowingShareSheet = true
                    }
                )
            }
            .alert(item: $viewModel.readingListDuplicateItem) { existing in
                Alert(
                    title: Text("Already in Reading List"),
                    message: Text("\"\(existing.title)\" is already saved."),
                    primaryButton: .default(Text("Update")) {
                        viewModel.readingListManager.updateExistingArticle(
                            id: existing.id,
                            title: viewModel.pageTitle
                        )
                        viewModel.readingListDuplicateItem = nil
                    },
                    secondaryButton: .cancel(Text("Open")) {
                        viewModel.readingListManager.duplicatePromptItem = nil
                        viewModel.readingListDuplicateItem = nil
                        viewModel.load(url: existing.url)
                    }
                )
            }
            .sheet(isPresented: $viewModel.isShowingQRScanner) {
                BrowserQRScannerView(
                    manager: viewModel.qrScannerManager,
                    isIncognito: viewModel.isCurrentTabIncognito,
                    onOpenURLCurrentTab: { url in
                        viewModel.openQRScannedURL(url, inNewTab: false)
                    },
                    onOpenURLNewTab: { url in
                        viewModel.openQRScannedURL(url, inNewTab: true)
                    }
                )
            }
            .sheet(isPresented: $viewModel.isShowingPDFExportSheet) {
                #if canImport(WebKit)
                BrowserPDFExportSheet(
                    manager: viewModel.pdfExportManager,
                    pageTitle: viewModel.pageTitle,
                    sourceURL: viewModel.currentURL,
                    readerArticle: viewModel.readerArticle,
                    readerSettings: viewModel.readerSettings,
                    webViewProvider: { viewModel.activePDFWebView() },
                    onImportToDownloads: { fileURL, filename in
                        try await viewModel.importPDFToDownloads(fileURL: fileURL, filename: filename)
                    }
                )
                #else
                BrowserPDFExportSheet(
                    manager: viewModel.pdfExportManager,
                    pageTitle: viewModel.pageTitle,
                    sourceURL: viewModel.currentURL,
                    readerArticle: viewModel.readerArticle,
                    readerSettings: viewModel.readerSettings,
                    onImportToDownloads: { fileURL, filename in
                        try await viewModel.importPDFToDownloads(fileURL: fileURL, filename: filename)
                    }
                )
                #endif
            }
            .alert(item: $viewModel.pendingCredentialSave) { pending in
                Alert(
                    title: Text(pending.isUpdate ? "Update Password?" : "Save Password?"),
                    message: Text("\(pending.isUpdate ? "Update" : "Save") password for \(pending.username) on \(pending.websiteName)?"),
                    primaryButton: .default(Text(pending.isUpdate ? "Update" : "Save")) {
                        viewModel.confirmPendingCredentialSave()
                    },
                    secondaryButton: .cancel(Text("Not Now")) {
                        viewModel.dismissPendingCredentialSave()
                    }
                )
            }
    }
}

#if os(iOS)
/// Attaches a single native right-edge swipe-left recognizer to the shared browser host view
/// so opening the tab switcher works on the home page, empty tabs, and loaded webpages alike.
private struct BrowserRightEdgeTabSwitcherGestureHost: UIViewRepresentable {
    @ObservedObject var viewModel: BrowserViewModel

    func makeCoordinator() -> Coordinator {
        Coordinator(viewModel: viewModel)
    }

    func makeUIView(context: Context) -> AnchorView {
        let view = AnchorView()
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        view.onWindowChange = { [weak coordinator = context.coordinator, weak view] in
            guard let coordinator, let view else { return }
            coordinator.attachIfNeeded(from: view)
        }
        return view
    }

    func updateUIView(_ uiView: AnchorView, context: Context) {
        context.coordinator.viewModel = viewModel
        context.coordinator.attachIfNeeded(from: uiView)
    }

    static func dismantleUIView(_ uiView: AnchorView, coordinator: Coordinator) {
        coordinator.detach()
    }

    final class AnchorView: UIView {
        var onWindowChange: (() -> Void)?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            onWindowChange?()
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        weak var viewModel: BrowserViewModel?
        private weak var anchorView: UIView?
        private weak var installedHostView: UIView?
        private var edgeRecognizer: UIScreenEdgePanGestureRecognizer?

        init(viewModel: BrowserViewModel) {
            self.viewModel = viewModel
        }

        func attachIfNeeded(from anchor: UIView) {
            anchorView = anchor
            guard let targetView = hostView(for: anchor) else {
                detach()
                return
            }
            if installedHostView === targetView, edgeRecognizer != nil {
                return
            }
            detach()
            let recognizer = UIScreenEdgePanGestureRecognizer(
                target: self,
                action: #selector(handleEdgePan(_:))
            )
            recognizer.edges = .right
            recognizer.delegate = self
            targetView.addGestureRecognizer(recognizer)
            installedHostView = targetView
            edgeRecognizer = recognizer
        }

        func detach() {
            if let recognizer = edgeRecognizer, let host = installedHostView {
                host.removeGestureRecognizer(recognizer)
            }
            edgeRecognizer = nil
            installedHostView = nil
        }

        private func hostView(for anchor: UIView) -> UIView? {
            var responder: UIResponder? = anchor
            while let current = responder {
                if let vc = current as? UIViewController {
                    return vc.view
                }
                responder = current.next
            }
            return anchor.window
        }

        @objc private func handleEdgePan(_ recognizer: UIScreenEdgePanGestureRecognizer) {
            guard recognizer.state == .ended else { return }
            let translationX = recognizer.translation(in: recognizer.view).x
            let velocityX = recognizer.velocity(in: recognizer.view).x
            guard translationX <= -70 || velocityX <= -300 else { return }
            guard let vm = viewModel, !vm.isShowingTabSwitcher else { return }
            vm.showTabSwitcher()
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard gestureRecognizer === edgeRecognizer,
                  let vm = viewModel,
                  let anchor = anchorView,
                  anchor.window != nil,
                  !anchor.isHidden else {
                return false
            }
            guard !vm.isShowingTabSwitcher,
                  !vm.isShowingPDFExportSheet,
                  vm.activePDFTab == nil,
                  vm.previewPlayerSource == nil,
                  !LIDOrientationManager.shared.isPlayerActive else {
                return false
            }
            if let presented = anchor.window?.rootViewController?.presentedViewController,
               !presented.isBeingDismissed {
                return false
            }
            return true
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            return gestureRecognizer === edgeRecognizer
        }

        deinit {
            detach()
        }
    }
}
#endif
#endif
