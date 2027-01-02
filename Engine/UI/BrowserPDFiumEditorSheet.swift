#if canImport(SwiftUI)
import Foundation
import SwiftUI
import UniformTypeIdentifiers
#if canImport(UIKit)
import UIKit
#endif

/// Full-featured Liquid Glass PDFium content editor sheet.
///
/// Extends LID's existing PDFKit viewer with genuine content editing:
/// existing text modification, adding/deleting text, font/size/color controls,
/// find & replace, image insertion/transform/extraction/deletion, shapes,
/// watermarks, headers/footers, page numbers, blank PDF creation, undo/redo,
/// and validated safe saving.
public struct BrowserPDFiumEditorSheet: View {
    public enum EditorTab: String, CaseIterable, Identifiable {
        case text = "Text"
        case objects = "Images & Shapes"
        case tools = "Document"

        public var id: String { rawValue }
    }

    @StateObject private var session: PDFEditSession
    @State private var currentPageIndex: Int
    private let totalPages: Int
    private let onDidSave: (Data, URL) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var selectedTab: EditorTab = .text
    @State private var isShowingDiscardAlert = false
    @State private var isShowingSignatureSaveAlert = false
    @State private var isShowingSaveCopyExporter = false
    @State private var isShowingBlankPDFExporter = false
    @State private var exportDocument: BrowserPDFFileDocument?
    @State private var isShowingImageImporter = false
    @State private var extractedTextPreview: String?
    @State private var isShowingExtractedImageExporter = false
    @State private var extractedImageData: Data?

    // Text editing state
    @State private var editingTextObject: PDFTextObjectInfo?
    @State private var editedTextValue = ""
    @State private var newTextValue = ""
    @State private var newTextFont = "Helvetica"
    @State private var newTextFontSize: Double = 14
    @State private var newTextColor = Color.black

    // Find & replace state
    @State private var findQuery = ""
    @State private var replaceQuery = ""
    @State private var caseSensitive = false
    @State private var wholeWord = false

    // Image / Shape state
    @State private var selectedShapeKind: PDFShapeKind = .rectangle
    @State private var shapeColor = Color.blue
    @State private var shapeFillEnabled = false
    @State private var transformObjectIndex: Int?
    @State private var transformDX: Double = 20
    @State private var transformDY: Double = 0
    @State private var transformRotation: Double = 0

    // Document tools state
    @State private var watermarkText = "CONFIDENTIAL"
    @State private var watermarkFontSize: Double = 42
    @State private var watermarkRotation: Double = 45
    @State private var headerText = ""
    @State private var footerText = ""
    @State private var includePageNumbers = true
    @State private var blankPageCount = 1

    public init(
        originalURL: URL,
        initialData: Data,
        initialPageIndex: Int,
        totalPages: Int,
        password: String? = nil,
        onDidSave: @escaping (Data, URL) -> Void
    ) {
        _session = StateObject(wrappedValue: PDFEditSession(
            originalURL: originalURL,
            initialData: initialData,
            password: password
        ))
        _currentPageIndex = State(initialValue: max(0, min(initialPageIndex, max(0, totalPages - 1))))
        self.totalPages = max(1, totalPages)
        self.onDidSave = onDidSave
    }

    public var body: some View {
        NavigationView {
            ZStack {
                FilesGlassBackdrop()
                    .ignoresSafeArea()

                VStack(spacing: 10) {
                    editorHeaderControls
                    statusBanner

                    Picker("Editor Section", selection: $selectedTab) {
                        ForEach(EditorTab.allCases) { tab in
                            Text(tab.rawValue).tag(tab)
                        }
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal, 16)

                    ScrollView {
                        VStack(spacing: 14) {
                            switch selectedTab {
                            case .text:
                                existingTextSection
                                addTextSection
                                findReplaceSection
                            case .objects:
                                existingImagesSection
                                insertImageSection
                                addShapeSection
                            case .tools:
                                watermarkSection
                                headerFooterSection
                                extractAndCreateSection
                            }
                        }
                        .padding(16)
                    }
                }
            }
            .navigationTitle("Edit PDF")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") {
                        if session.isDirty {
                            isShowingDiscardAlert = true
                        } else {
                            session.discardRecoveryCopy()
                            dismiss()
                        }
                    }
                }
                ToolbarItemGroup(placement: .confirmationAction) {
                    Button {
                        session.undo(currentPageIndex: currentPageIndex)
                    } label: {
                        Image(systemName: "arrow.uturn.backward")
                    }
                    .disabled(!session.canUndo)
                    .accessibilityLabel("Undo")

                    Button {
                        session.redo(currentPageIndex: currentPageIndex)
                    } label: {
                        Image(systemName: "arrow.uturn.forward")
                    }
                    .disabled(!session.canRedo)
                    .accessibilityLabel("Redo")

                    Menu {
                        Button("Save Changes") {
                            if session.hasDigitalSignatures {
                                isShowingSignatureSaveAlert = true
                            } else {
                                saveOverOriginal()
                            }
                        }
                        .disabled(!session.isDirty)

                        Button("Save a Copy…") {
                            exportDocument = BrowserPDFFileDocument(data: session.workingData)
                            isShowingSaveCopyExporter = true
                        }
                    } label: {
                        Text("Save").fontWeight(.semibold)
                    }
                }
            }
        }
        .onAppear {
            session.refreshPageObjects(pageIndex: currentPageIndex)
        }
        .onChange(of: currentPageIndex) { newIndex in
            session.refreshPageObjects(pageIndex: newIndex)
        }
        .alert("Discard Unsaved Changes?", isPresented: $isShowingDiscardAlert) {
            Button("Discard", role: .destructive) {
                session.discardRecoveryCopy()
                dismiss()
            }
            Button("Keep Editing", role: .cancel) {}
        } message: {
            Text("Your edits will be lost unless you save the PDF.")
        }
        .alert("Digital Signature Warning", isPresented: $isShowingSignatureSaveAlert) {
            Button("Save Anyway", role: .destructive) { saveOverOriginal() }
            Button("Save a Copy") {
                exportDocument = BrowserPDFFileDocument(data: session.workingData)
                isShowingSaveCopyExporter = true
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This PDF contains digital signatures. Saving over the original will invalidate existing signatures.")
        }
        .sheet(item: $editingTextObject) { obj in
            editTextObjectSheet(obj)
        }
        .fileImporter(
            isPresented: $isShowingImageImporter,
            allowedContentTypes: [.png, .jpeg],
            allowsMultipleSelection: false
        ) { result in
            handleImportedImage(result)
        }
        .fileExporter(
            isPresented: $isShowingSaveCopyExporter,
            document: exportDocument,
            contentType: .pdf,
            defaultFilename: suggestedCopyFilename()
        ) { result in
            if case .success(let savedURL) = result {
                onDidSave(session.workingData, savedURL)
                session.discardRecoveryCopy()
                dismiss()
            }
        }
        .fileExporter(
            isPresented: $isShowingBlankPDFExporter,
            document: exportDocument,
            contentType: .pdf,
            defaultFilename: "Blank.pdf"
        ) { _ in }
        .fileExporter(
            isPresented: $isShowingExtractedImageExporter,
            document: extractedImageData.map { BinaryDataDocument(data: $0) },
            contentType: .data,
            defaultFilename: "extracted_image.bin"
        ) { _ in }
    }

    // MARK: - Header & Status

    private var editorHeaderControls: some View {
        HStack(spacing: 12) {
            if totalPages > 1 {
                Button {
                    currentPageIndex = max(0, currentPageIndex - 1)
                } label: {
                    Image(systemName: "chevron.left")
                        .frame(width: 28, height: 28)
                }
                .disabled(currentPageIndex <= 0)
            }

            Text("Page \(currentPageIndex + 1) of \(totalPages)")
                .font(.caption.weight(.semibold))
                .monospacedDigit()

            if totalPages > 1 {
                Button {
                    currentPageIndex = min(totalPages - 1, currentPageIndex + 1)
                } label: {
                    Image(systemName: "chevron.right")
                        .frame(width: 28, height: 28)
                }
                .disabled(currentPageIndex >= totalPages - 1)
            }

            Spacer()

            if session.hasDigitalSignatures {
                Label("Signed", systemImage: "exclamationmark.shield")
                    .font(.caption2.weight(.semibold))
                    .foregroundColor(.orange)
            }
            if session.isDirty {
                Text("Unsaved")
                    .font(.caption2.weight(.bold))
                    .foregroundColor(.accentColor)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.accentColor.opacity(0.14), in: Capsule())
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .liquidGlassCapsule()
        .padding(.horizontal, 16)
        .padding(.top, 6)
    }

    @ViewBuilder
    private var statusBanner: some View {
        if let err = session.lastErrorMessage {
            Text(err)
                .font(.caption.weight(.medium))
                .foregroundColor(.red)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .liquidGlassCapsule()
                .padding(.horizontal, 16)
        } else if let msg = session.lastStatusMessage {
            Text(msg)
                .font(.caption.weight(.medium))
                .foregroundColor(.green)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .liquidGlassCapsule()
                .padding(.horizontal, 16)
        }
    }

    // MARK: - Text Sections

    private var existingTextSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("EXISTING TEXT OBJECTS (\(session.textObjects.count))")
                .font(.caption2.weight(.bold))
                .foregroundColor(.accentColor)

            if session.textObjects.isEmpty {
                Text("No editable text objects were found on this page.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            } else {
                ForEach(session.textObjects.prefix(30)) { obj in
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(obj.text.isEmpty ? "(Empty)" : obj.text)
                                .font(.subheadline)
                                .lineLimit(2)
                            Text("\(obj.fontName ?? "Font") · \(Int(obj.fontSize)) pt")
                                .font(.caption2)
                                .foregroundColor(.secondary)
                        }
                        Spacer()
                        Button("Edit") {
                            editedTextValue = obj.text
                            editingTextObject = obj
                        }
                        .font(.caption.weight(.semibold))
                        .disabled(!obj.isEditable)

                        Button(role: .destructive) {
                            deleteObject(index: obj.id, label: "Delete Text")
                        } label: {
                            Image(systemName: "trash")
                                .font(.caption)
                        }
                    }
                    .padding(.vertical, 4)
                    Divider().opacity(0.35)
                }
            }
        }
        .padding(16)
        .modifier(PDFiumGlassCard())
    }

    private var addTextSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("ADD TEXT")
                .font(.caption2.weight(.bold))
                .foregroundColor(.accentColor)

            TextField("New text", text: $newTextValue)
                .font(.subheadline)
                .padding(10)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))

            HStack {
                Picker("Font", selection: $newTextFont) {
                    ForEach(PDFiumTextEditor.supportedStandardFonts, id: \.self) { font in
                        Text(font).tag(font)
                    }
                }
                .pickerStyle(.menu)
                Spacer()
                ColorPicker("", selection: $newTextColor)
                    .labelsHidden()
            }

            HStack {
                Text("Size: \(Int(newTextFontSize)) pt")
                    .font(.caption)
                Slider(value: $newTextFontSize, in: 8...72, step: 1)
            }

            Button {
                addNewText()
            } label: {
                Text("Insert Text on Page \(currentPageIndex + 1)")
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(Color.accentColor, in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(newTextValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .padding(16)
        .modifier(PDFiumGlassCard())
    }

    private var findReplaceSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("FIND & REPLACE")
                .font(.caption2.weight(.bold))
                .foregroundColor(.orange)

            TextField("Find text", text: $findQuery)
                .font(.subheadline)
                .padding(10)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))

            TextField("Replace with", text: $replaceQuery)
                .font(.subheadline)
                .padding(10)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))

            HStack {
                Toggle("Case Sensitive", isOn: $caseSensitive)
                    .font(.caption)
                Toggle("Whole Word", isOn: $wholeWord)
                    .font(.caption)
            }

            Button {
                runFindAndReplace()
            } label: {
                Text("Replace All")
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(Color.orange, in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(findQuery.isEmpty)
        }
        .padding(16)
        .modifier(PDFiumGlassCard())
    }

    // MARK: - Images & Shapes

    private var existingImagesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("IMAGES ON PAGE (\(session.imageObjects.count))")
                .font(.caption2.weight(.bold))
                .foregroundColor(.purple)

            if session.imageObjects.isEmpty {
                Text("No embedded images found on this page.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            } else {
                ForEach(session.imageObjects) { img in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("Image #\(img.id) · \(img.pixelWidth)×\(img.pixelHeight) px")
                                .font(.subheadline.weight(.medium))
                            Spacer()
                            Button("Extract") {
                                extractImage(objectIndex: img.id)
                            }
                            .font(.caption.weight(.semibold))

                            Button(role: .destructive) {
                                deleteObject(index: img.id, label: "Delete Image")
                            } label: {
                                Image(systemName: "trash").font(.caption)
                            }
                        }

                        HStack(spacing: 12) {
                            Button("Rotate 90°") {
                                transformImage(objectIndex: img.id, dx: 0, dy: 0, rotation: 90)
                            }
                            .font(.caption)
                            Button("Move +20pt") {
                                transformImage(objectIndex: img.id, dx: 20, dy: 0, rotation: 0)
                            }
                            .font(.caption)
                            Button("Scale 1.1×") {
                                transformImage(objectIndex: img.id, dx: 0, dy: 0, scale: 1.1)
                            }
                            .font(.caption)
                        }
                    }
                    Divider().opacity(0.35)
                }
            }
        }
        .padding(16)
        .modifier(PDFiumGlassCard())
    }

    private var insertImageSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("INSERT IMAGE")
                .font(.caption2.weight(.bold))
                .foregroundColor(.purple)

            Button {
                isShowingImageImporter = true
            } label: {
                Label("Choose Image (PNG / JPEG)", systemImage: "photo.badge.plus")
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(Color.purple, in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(16)
        .modifier(PDFiumGlassCard())
    }

    private var addShapeSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("ADD SHAPE")
                .font(.caption2.weight(.bold))
                .foregroundColor(.blue)

            Picker("Shape", selection: $selectedShapeKind) {
                Text("Rectangle").tag(PDFShapeKind.rectangle)
                Text("Line").tag(PDFShapeKind.line)
            }
            .pickerStyle(.segmented)

            HStack {
                ColorPicker("Stroke", selection: $shapeColor)
                if selectedShapeKind == .rectangle {
                    Toggle("Fill", isOn: $shapeFillEnabled)
                }
            }
            .font(.caption)

            Button {
                addShape()
            } label: {
                Text("Insert Shape on Page \(currentPageIndex + 1)")
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(Color.blue, in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(16)
        .modifier(PDFiumGlassCard())
    }

    // MARK: - Document Tools

    private var watermarkSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("WATERMARK")
                .font(.caption2.weight(.bold))
                .foregroundColor(.accentColor)

            TextField("Watermark text", text: $watermarkText)
                .font(.subheadline)
                .padding(10)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))

            HStack {
                Text("Size: \(Int(watermarkFontSize)) pt").font(.caption)
                Slider(value: $watermarkFontSize, in: 16...96, step: 2)
            }

            Button {
                applyWatermark()
            } label: {
                Text("Apply Watermark to All Pages")
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(Color.accentColor, in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(16)
        .modifier(PDFiumGlassCard())
    }

    private var headerFooterSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("HEADERS, FOOTERS & PAGE NUMBERS")
                .font(.caption2.weight(.bold))
                .foregroundColor(.accentColor)

            TextField("Header (optional)", text: $headerText)
                .font(.subheadline)
                .padding(10)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))

            TextField("Footer (optional)", text: $footerText)
                .font(.subheadline)
                .padding(10)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))

            Toggle("Include Page Numbers (Page X of Y)", isOn: $includePageNumbers)
                .font(.caption)

            Button {
                applyHeadersFooters()
            } label: {
                Text("Apply to All Pages")
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(Color.accentColor, in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(16)
        .modifier(PDFiumGlassCard())
    }

    private var extractAndCreateSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("EXTRACT & CREATE")
                .font(.caption2.weight(.bold))
                .foregroundColor(.secondary)

            Button {
                do {
                    extractedTextPreview = try PDFiumPage.extractText(
                        in: session.workingData,
                        pageIndex: currentPageIndex,
                        password: session.password
                    )
                } catch {
                    session.setError(error.localizedDescription)
                }
            } label: {
                Label("Extract Text from Page \(currentPageIndex + 1)", systemImage: "doc.plaintext")
                    .font(.subheadline.weight(.medium))
            }

            if let preview = extractedTextPreview {
                Text(preview.isEmpty ? "No text found on this page." : preview)
                    .font(.caption)
                    .textSelection(.enabled)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
            }

            Divider().opacity(0.35)

            Stepper("Blank PDF Pages: \(blankPageCount)", value: $blankPageCount, in: 1...50)
                .font(.subheadline)

            Button {
                do {
                    let blankData = try PDFiumDocument.createBlankPDF(pageCount: blankPageCount)
                    exportDocument = BrowserPDFFileDocument(data: blankData)
                    isShowingBlankPDFExporter = true
                } catch {
                    session.setError(error.localizedDescription)
                }
            } label: {
                Label("Create Blank PDF…", systemImage: "doc.badge.plus")
                    .font(.subheadline.weight(.semibold))
            }
        }
        .padding(16)
        .modifier(PDFiumGlassCard())
    }

    private func editTextObjectSheet(_ obj: PDFTextObjectInfo) -> some View {
        NavigationView {
            VStack(spacing: 16) {
                TextEditor(text: $editedTextValue)
                    .padding(10)
                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12))
                Text("Original font is preserved when replacement glyphs are supported.")
                    .font(.caption)
                    .foregroundColor(.secondary)
                Spacer()
            }
            .padding()
            .navigationTitle("Edit Text")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { editingTextObject = nil }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Apply") {
                        do {
                            let updated = try PDFiumTextEditor.updateTextObject(
                                in: session.workingData,
                                pageIndex: currentPageIndex,
                                objectIndex: obj.id,
                                newText: editedTextValue,
                                password: session.password
                            )
                            session.applyEditedData(updated, label: "Edit Text")
                            session.refreshPageObjects(pageIndex: currentPageIndex)
                            editingTextObject = nil
                        } catch {
                            session.setError(error.localizedDescription)
                            editingTextObject = nil
                        }
                    }
                }
            }
        }
    }

    // MARK: - Actions

    private func addNewText() {
        do {
            let updated = try PDFiumTextEditor.addText(
                in: session.workingData,
                pageIndex: currentPageIndex,
                text: newTextValue,
                x: 60,
                y: 700,
                fontName: newTextFont,
                fontSize: newTextFontSize,
                color: rgbaColor(from: newTextColor),
                password: session.password
            )
            session.applyEditedData(updated, label: "Add Text")
            newTextValue = ""
            session.refreshPageObjects(pageIndex: currentPageIndex)
        } catch {
            session.setError(error.localizedDescription)
        }
    }

    private func runFindAndReplace() {
        do {
            let result = try PDFiumTextEditor.findAndReplace(
                in: session.workingData,
                searchQuery: findQuery,
                replacement: replaceQuery,
                options: PDFFindReplaceOptions(caseSensitive: caseSensitive, wholeWord: wholeWord),
                password: session.password
            )
            if result.replacedCount > 0 {
                session.applyEditedData(
                    result.updatedData,
                    label: "Replace All",
                    status: "Replaced \(result.replacedCount), skipped \(result.skippedCount)"
                )
                session.refreshPageObjects(pageIndex: currentPageIndex)
            } else {
                session.setError("No matching editable text found (skipped \(result.skippedCount)).")
            }
        } catch {
            session.setError(error.localizedDescription)
        }
    }

    private func deleteObject(index: Int, label: String) {
        do {
            let updated = try PDFiumObjectEditor.deleteObject(
                in: session.workingData,
                pageIndex: currentPageIndex,
                objectIndex: index,
                password: session.password
            )
            session.applyEditedData(updated, label: label)
            session.refreshPageObjects(pageIndex: currentPageIndex)
        } catch {
            session.setError(error.localizedDescription)
        }
    }

    private func handleImportedImage(_ result: Result<[URL], Error>) {
        guard case .success(let urls) = result, let url = urls.first else { return }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let imageData = try? Data(contentsOf: url) else {
            session.setError("Could not read selected image file.")
            return
        }
        do {
            let updated = try PDFiumImageEditor.insertImage(
                in: session.workingData,
                pageIndex: currentPageIndex,
                imageData: imageData,
                targetRect: PDFRect(left: 72, bottom: 520, right: 272, top: 680),
                password: session.password
            )
            session.applyEditedData(updated, label: "Insert Image")
            session.refreshPageObjects(pageIndex: currentPageIndex)
        } catch {
            session.setError(error.localizedDescription)
        }
    }

    private func transformImage(objectIndex: Int, dx: Double, dy: Double, scale: Double = 1, rotation: Double = 0) {
        do {
            let updated = try PDFiumImageEditor.transformImage(
                in: session.workingData,
                pageIndex: currentPageIndex,
                objectIndex: objectIndex,
                translateX: dx,
                translateY: dy,
                scaleX: scale,
                scaleY: scale,
                rotationDegrees: rotation,
                password: session.password
            )
            session.applyEditedData(updated, label: "Transform Image")
            session.refreshPageObjects(pageIndex: currentPageIndex)
        } catch {
            session.setError(error.localizedDescription)
        }
    }

    private func extractImage(objectIndex: Int) {
        do {
            extractedImageData = try PDFiumImageEditor.extractImageData(
                in: session.workingData,
                pageIndex: currentPageIndex,
                objectIndex: objectIndex,
                password: session.password
            )
            isShowingExtractedImageExporter = true
        } catch {
            session.setError(error.localizedDescription)
        }
    }

    private func addShape() {
        let stroke = rgbaColor(from: shapeColor)
        let fill: PDFRGBAColor? = shapeFillEnabled ? PDFRGBAColor(red: stroke.red, green: stroke.green, blue: stroke.blue, alpha: 60) : nil
        let spec = PDFShapeSpec(
            kind: selectedShapeKind,
            rect: PDFRect(left: 80, bottom: 400, right: 280, top: 500),
            strokeColor: stroke,
            fillColor: fill,
            strokeWidth: 2
        )
        do {
            let updated = try PDFiumObjectEditor.addShape(
                in: session.workingData,
                pageIndex: currentPageIndex,
                spec: spec,
                password: session.password
            )
            session.applyEditedData(updated, label: "Add Shape")
            session.refreshPageObjects(pageIndex: currentPageIndex)
        } catch {
            session.setError(error.localizedDescription)
        }
    }

    private func applyWatermark() {
        do {
            let updated = try PDFiumObjectEditor.applyWatermark(
                in: session.workingData,
                spec: PDFWatermarkSpec(
                    text: watermarkText,
                    fontSize: watermarkFontSize,
                    rotationDegrees: watermarkRotation
                ),
                password: session.password
            )
            session.applyEditedData(updated, label: "Apply Watermark")
            session.refreshPageObjects(pageIndex: currentPageIndex)
        } catch {
            session.setError(error.localizedDescription)
        }
    }

    private func applyHeadersFooters() {
        do {
            let updated = try PDFiumObjectEditor.applyHeadersFooters(
                in: session.workingData,
                spec: PDFHeaderFooterSpec(
                    headerText: headerText.isEmpty ? nil : headerText,
                    footerText: footerText.isEmpty ? nil : footerText,
                    includePageNumbers: includePageNumbers
                ),
                password: session.password
            )
            session.applyEditedData(updated, label: "Apply Headers/Footers")
            session.refreshPageObjects(pageIndex: currentPageIndex)
        } catch {
            session.setError(error.localizedDescription)
        }
    }

    private func saveOverOriginal() {
        do {
            let result = try session.saveOverOriginal()
            onDidSave(session.workingData, result.savedURL)
            dismiss()
        } catch {
            session.setError(error.localizedDescription)
        }
    }

    private func suggestedCopyFilename() -> String {
        let base = session.originalURL.deletingPathExtension().lastPathComponent
        return "\(base)_edited.pdf"
    }

    private func rgbaColor(from color: Color) -> PDFRGBAColor {
        #if canImport(UIKit)
        let uiColor = UIColor(color)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 1
        uiColor.getRed(&r, green: &g, blue: &b, alpha: &a)
        return PDFRGBAColor(
            red: UInt8(max(0, min(255, Int(r * 255)))),
            green: UInt8(max(0, min(255, Int(g * 255)))),
            blue: UInt8(max(0, min(255, Int(b * 255)))),
            alpha: UInt8(max(0, min(255, Int(a * 255))))
        )
        #else
        return .black
        #endif
    }
}

private struct BinaryDataDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.data] }
    var data: Data

    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        self.data = configuration.file.regularFileContents ?? Data()
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

private struct PDFiumGlassCard: ViewModifier {
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        content
            .background(.ultraThinMaterial, in: shape)
            .overlay(shape.stroke(Color.primary.opacity(0.08), lineWidth: 0.75))
            .shadow(color: Color.black.opacity(0.08), radius: 10, x: 0, y: 4)
    }
}
#endif
