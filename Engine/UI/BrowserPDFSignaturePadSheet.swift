#if canImport(SwiftUI)
import Foundation
import SwiftUI

/// Compact signature creation pad. After tapping **Use Signature**,
/// the user returns directly to the PDF and taps anywhere on any page to place it.
public struct BrowserPDFSignaturePadSheet: View {
    public let onConfirm: ([[CGPoint]]) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var strokes: [[CGPoint]] = []
    @State private var activeStrokeIndex: Int?

    public init(onConfirm: @escaping ([[CGPoint]]) -> Void) {
        self.onConfirm = onConfirm
    }

    public var body: some View {
        NavigationView {
            ZStack {
                FilesGlassBackdrop()
                    .ignoresSafeArea()

                VStack(spacing: 16) {
                    Text("Draw your signature, then tap anywhere on the PDF to place it.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)

                    GeometryReader { geo in
                        Canvas { context, size in
                            for stroke in strokes {
                                guard let first = stroke.first else { continue }
                                var path = Path()
                                path.move(to: CGPoint(x: first.x * size.width, y: first.y * size.height))
                                for pt in stroke.dropFirst() {
                                    path.addLine(to: CGPoint(x: pt.x * size.width, y: pt.y * size.height))
                                }
                                context.stroke(path, with: .color(.primary), lineWidth: 2.5)
                            }
                        }
                        .background(Color.primary.opacity(0.05))
                        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 18, style: .continuous)
                                .stroke(Color.primary.opacity(0.15), lineWidth: 1)
                        )
                        .gesture(
                            DragGesture(minimumDistance: 0)
                                .onChanged { value in
                                    let point = CGPoint(
                                        x: min(max(value.location.x / max(geo.size.width, 1), 0), 1),
                                        y: min(max(value.location.y / max(geo.size.height, 1), 0), 1)
                                    )
                                    if let idx = activeStrokeIndex, strokes.indices.contains(idx) {
                                        strokes[idx].append(point)
                                    } else {
                                        strokes.append([point])
                                        activeStrokeIndex = strokes.count - 1
                                    }
                                }
                                .onEnded { _ in activeStrokeIndex = nil }
                        )
                    }
                    .frame(height: 190)

                    HStack(spacing: 12) {
                        Button("Clear") {
                            strokes = []
                            activeStrokeIndex = nil
                        }
                        .font(.subheadline.weight(.medium))
                        .padding(.horizontal, 18)
                        .padding(.vertical, 10)
                        .liquidGlassCapsule()

                        Spacer()

                        Button {
                            onConfirm(strokes)
                            dismiss()
                        } label: {
                            Text("Use Signature")
                                .font(.subheadline.weight(.semibold))
                                .foregroundColor(.white)
                                .padding(.horizontal, 20)
                                .padding(.vertical, 10)
                                .background(Color.accentColor, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .disabled(strokes.allSatisfy { $0.count < 2 })
                    }
                }
                .padding(20)
            }
            .navigationTitle("Signature")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }
}
#endif
