import SwiftUI
import PencilKit

private final class RippleDrawingStore: ObservableObject {
    let canvas = PKCanvasView()
}

private struct RipplePaper: UIViewRepresentable {
    let canvas: PKCanvasView
    @Binding var hasStrokes: Bool
    @Binding var canUndo: Bool

    final class Coordinator: NSObject, PKCanvasViewDelegate {
        @Binding var hasStrokes: Bool
        @Binding var canUndo: Bool
        init(hasStrokes: Binding<Bool>, canUndo: Binding<Bool>) {
            _hasStrokes = hasStrokes
            _canUndo = canUndo
        }
        func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
            let filled = !canvasView.drawing.strokes.isEmpty
            if hasStrokes != filled { hasStrokes = filled }
            let undoable = canvasView.undoManager?.canUndo ?? false
            if canUndo != undoable { canUndo = undoable }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(hasStrokes: $hasStrokes, canUndo: $canUndo) }

    func makeUIView(context: Context) -> PKCanvasView {
        canvas.overrideUserInterfaceStyle = .light
        canvas.backgroundColor = .white
        canvas.drawingPolicy = .anyInput
        canvas.isScrollEnabled = false
        canvas.tool = PKInkingTool(.pen, color: .black, width: 4)
        canvas.delegate = context.coordinator
        return canvas
    }
    func updateUIView(_ view: PKCanvasView, context: Context) {}
}

/// Keep strokes editable until the image has actually been attached.
struct RippleDrawing: View {
    let attach: (Data) async -> Bool
    @Environment(\.dismiss) private var dismiss
    @StateObject private var store = RippleDrawingStore()
    private var canvas: PKCanvasView { store.canvas }
    @State private var saving = false
    @State private var hasStrokes = false
    @State private var canUndo = false
    @State private var confirmDiscard = false
    @State private var saveTask: Task<Void, Never>?
    @State private var error = ""
    @State private var chosen = 0
    private let colors: [UIColor] = [.black, .systemBlue, .systemRed, .systemGreen]

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                RipplePaper(canvas: canvas, hasStrokes: $hasStrokes, canUndo: $canUndo)
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .strokeBorder(Color(uiColor: .separator), lineWidth: 1)
                            .allowsHitTesting(false)
                    )
                    .accessibilityLabel("画布")
                HStack(spacing: 4) {
                    ForEach(colors.indices, id: \.self) { i in
                        Button {
                            chosen = i
                            RippleHaptic.selection()
                            canvas.tool = PKInkingTool(.pen, color: colors[i], width: 4)
                        } label: {
                            Circle().fill(Color(uiColor: colors[i])).frame(width: 24, height: 24)
                                .overlay(Circle().stroke(.gray, lineWidth: 1))
                                .padding(4).overlay(Circle().stroke(chosen == i ? RippleInk.accent : .clear, lineWidth: 2))
                                .frame(width: 44, height: 44).contentShape(Rectangle())
                        }
                        .accessibilityLabel(["黑色","蓝色","红色","绿色"][i])
                        .accessibilityAddTraits(chosen == i ? [.isSelected] : [])
                    }
                    Spacer()
                    Button {
                        chosen = -1
                        RippleHaptic.selection()
                        canvas.tool = PKEraserTool(.vector)
                    } label: {
                        RippleIcon(.eraser).frame(width: 44, height: 44)
                            .background(chosen == -1 ? RippleInk.chip : .clear, in: Circle())
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("橡皮擦")
                    .accessibilityAddTraits(chosen == -1 ? [.isSelected] : [])
                    Button {
                        canvas.undoManager?.undo()
                        canUndo = canvas.undoManager?.canUndo ?? false
                    } label: {
                        RippleIcon(.undo).frame(width: 44, height: 44).contentShape(Rectangle())
                    }
                    .disabled(!canUndo)
                    .opacity(canUndo ? 1 : 0.4)
                    .accessibilityLabel("撤销")
                }.buttonStyle(RipplePress())
            }
            .disabled(saving)
            .padding(14)
            .background(RippleInk.canvas)
            .navigationTitle("绘画").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        if !canvas.drawing.strokes.isEmpty {
                            confirmDiscard = true
                        } else {
                            dismiss()
                        }
                    }.disabled(saving)
                }
                ToolbarItem(placement: .confirmationAction) { Button("添加", action: save).disabled(saving) }
            }
            .confirmationDialog("放弃这幅画？", isPresented: $confirmDiscard, titleVisibility: .visible) {
                Button("放弃", role: .destructive) { dismiss() }
                Button("继续绘画", role: .cancel) {}
            }
            .safeAreaInset(edge: .bottom) {
                if !error.isEmpty {
                    HStack {
                        Text(error).font(.footnote).foregroundStyle(RippleInk.warning)
                        Button("重试", action: save)
                            .disabled(saving)
                            .buttonStyle(RipplePress())
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }.frame(minHeight: 44)
                }
            }
        }
        .interactiveDismissDisabled(saving || hasStrokes)
        .onDisappear {
            saveTask?.cancel()
            saveTask = nil
        }
    }

    private func save() {
        let bounds = canvas.bounds
        guard !bounds.isEmpty, !canvas.drawing.strokes.isEmpty else { error = "先在画布上画几笔吧"; return }
        let drawing = canvas.drawing
        let scale = min(2, 1600 / max(bounds.width, bounds.height))
        error = ""
        saving = true
        saveTask?.cancel()
        saveTask = Task {
            let data = await Task.detached(priority: .userInitiated) { () -> Data? in
                guard !Task.isCancelled else { return nil }
                // Force light trait collection so dynamic PencilKit ink never inverts on a white canvas in Dark Mode.
                var rendered: UIImage?
                UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
                    rendered = drawing.image(from: bounds, scale: scale)
                }
                guard !Task.isCancelled, let image = rendered else { return nil }
                let format = UIGraphicsImageRendererFormat()
                format.scale = scale
                format.opaque = true
                return UIGraphicsImageRenderer(size: bounds.size, format: format).jpegData(withCompressionQuality: 0.92) { ctx in
                    UIColor.white.setFill()
                    ctx.fill(CGRect(origin: .zero, size: bounds.size))
                    image.draw(at: .zero)
                }
            }.value
            guard !Task.isCancelled else {
                saving = false
                saveTask = nil
                return
            }
            if let data, await attach(data) {
                saving = false
                saveTask = nil
                dismiss()
            } else {
                error = "图片未能添加，请检查当前对话和附件数量"
                saving = false
                saveTask = nil
            }
        }
    }
}
