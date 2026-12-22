import SwiftUI
import PencilKit

private struct RipplePaper: UIViewRepresentable {
    let canvas: PKCanvasView
    func makeUIView(context: Context) -> PKCanvasView {
        canvas.overrideUserInterfaceStyle = .light
        canvas.backgroundColor = .white
        canvas.drawingPolicy = .anyInput
        canvas.isScrollEnabled = false
        canvas.tool = PKInkingTool(.pen, color: .black, width: 4)
        return canvas
    }
    func updateUIView(_ view: PKCanvasView, context: Context) {}
}

/// Keep strokes editable until the image has actually been attached.
struct RippleDrawing: View {
    let attach: (Data) async -> Bool
    @Environment(\.dismiss) private var dismiss
    @State private var canvas = PKCanvasView()
    @State private var saving = false
    @State private var error = ""
    @State private var chosen = 0
    private let colors: [UIColor] = [.black, .systemBlue, .systemRed, .systemGreen]

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                RipplePaper(canvas: canvas)
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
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
                        }.accessibilityLabel(["黑色","蓝色","红色","绿色"][i])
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
                    }.accessibilityLabel("橡皮擦")
                    Button { canvas.undoManager?.undo() } label: {
                        RippleIcon(.undo).frame(width: 44, height: 44).contentShape(Rectangle())
                    }.accessibilityLabel("撤销")
                }.buttonStyle(RipplePress())
            }
            .disabled(saving)
            .padding(14)
            .background(RippleInk.canvas)
            .navigationTitle("绘画").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() }.disabled(saving) }
                ToolbarItem(placement: .confirmationAction) { Button("添加", action: save).disabled(saving) }
            }
            .safeAreaInset(edge: .bottom) {
                if !error.isEmpty {
                    HStack {
                        Text(error).font(.footnote).foregroundStyle(.orange)
                        Button("重试", action: save).disabled(saving).buttonStyle(RipplePress())
                    }.frame(minHeight: 44)
                }
            }
        }
    }

    private func save() {
        let bounds = canvas.bounds
        guard !bounds.isEmpty, !canvas.drawing.strokes.isEmpty else { error = "先在画布上画几笔吧"; return }
        let drawing = canvas.drawing
        let scale = min(2, 1600 / max(bounds.width, bounds.height))
        error = ""
        saving = true
        Task {
            let data = await Task.detached(priority: .userInitiated) {
                let format = UIGraphicsImageRendererFormat()
                format.scale = scale
                format.opaque = true
                let image = drawing.image(from: bounds, scale: scale)
                return UIGraphicsImageRenderer(size: bounds.size, format: format).jpegData(withCompressionQuality: 0.92) { ctx in
                    UIColor.white.setFill()
                    ctx.fill(CGRect(origin: .zero, size: bounds.size))
                    image.draw(at: .zero)
                }
            }.value
            if await attach(data) { dismiss() }
            else { error = "图片未能添加，请检查当前对话和附件数量" }
            saving = false
        }
    }
}
