import SwiftUI
import UIKit

// MARK: - photo library picker

struct PhotoPicker: UIViewControllerRepresentable {
    @Binding var image: UIImage?
    @Binding var isPresented: Bool

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .photoLibrary
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let parent: PhotoPicker
        init(_ parent: PhotoPicker) { self.parent = parent }

        func imagePickerController(_ picker: UIImagePickerController,
                                   didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let img = info[.originalImage] as? UIImage {
                parent.image = img
            }
            parent.isPresented = false
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            parent.isPresented = false
        }
    }
}

// MARK: - cropper

/// Full-featured crop editor with pan / pinch-zoom / rule-of-thirds grid / reset.
/// Output is rendered at exactly the target aspect (1536:969 by default) at 1× pixel scale.
struct ImageCropperView: View {
    @Environment(\.dismiss) private var dismiss
    let sourceImage: UIImage
    let targetAspect: CGFloat
    let onConfirm: (UIImage) -> Void

    @State private var scale: CGFloat = 1.0
    @State private var lastScale: CGFloat = 1.0
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero
    @State private var cropSize: CGSize = .zero

    var body: some View {
        NavigationStack {
            GeometryReader { geo in
                let size = fittedCropSize(in: geo.size)

                ZStack {
                    Color.black.ignoresSafeArea()

                    VStack(spacing: 16) {
                        Spacer()

                        cropArea(size: size)

                        VStack(spacing: 6) {
                            Text("Kéo để di chuyển · Chụm 2 ngón để zoom")
                                .font(.footnote)
                                .foregroundColor(.white.opacity(0.85))
                            Text("Scale: \(String(format: "%.2f", scale))×")
                                .font(.caption)
                                .foregroundColor(.white.opacity(0.6))
                        }
                        .padding(.bottom, 20)
                    }
                }
                .onAppear {
                    if cropSize == .zero {
                        cropSize = size
                    }
                }
            }
            .navigationTitle("Căn chỉnh ảnh")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Huỷ") { dismiss() }
                        .foregroundColor(.white)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Xong") {
                        if let cropped = renderCrop() {
                            onConfirm(cropped)
                        }
                        dismiss()
                    }
                    .foregroundColor(.white)
                    .bold()
                }
                ToolbarItem(placement: .bottomBar) {
                    Button("Reset") {
                        scale = 1.0
                        lastScale = 1.0
                        offset = .zero
                        lastOffset = .zero
                    }
                    .foregroundColor(.white)
                }
            }
        }
    }

    private func cropArea(size: CGSize) -> some View {
        Image(uiImage: sourceImage)
            .resizable()
            .aspectRatio(contentMode: .fill)
            .frame(width: size.width, height: size.height)
            .scaleEffect(scale)
            .offset(offset)
            .clipped()
            .contentShape(Rectangle())
            .overlay(gridOverlay)
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(Color.white, lineWidth: 2)
            )
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .gesture(
                SimultaneousGesture(
                    MagnificationGesture()
                        .onChanged { v in
                            let newScale = lastScale * v
                            scale = max(1.0, min(newScale, 8.0))
                        }
                        .onEnded { _ in
                            lastScale = scale
                            clampOffset(cropSize: size)
                            lastOffset = offset
                        },
                    DragGesture()
                        .onChanged { v in
                            offset = CGSize(
                                width: lastOffset.width + v.translation.width,
                                height: lastOffset.height + v.translation.height
                            )
                        }
                        .onEnded { _ in
                            clampOffset(cropSize: size)
                            lastOffset = offset
                        }
                )
            )
    }

    private var gridOverlay: some View {
        GeometryReader { geo in
            Path { path in
                let w = geo.size.width
                let h = geo.size.height
                for i in 1..<3 {
                    let x = w * CGFloat(i) / 3
                    path.move(to: CGPoint(x: x, y: 0))
                    path.addLine(to: CGPoint(x: x, y: h))
                    let y = h * CGFloat(i) / 3
                    path.move(to: CGPoint(x: 0, y: y))
                    path.addLine(to: CGPoint(x: w, y: y))
                }
            }
            .stroke(Color.white.opacity(0.4), lineWidth: 0.5)
        }
        .allowsHitTesting(false)
    }

    private func fittedCropSize(in container: CGSize) -> CGSize {
        let maxWidth = container.width - 32
        let maxHeight = container.height - 200
        guard maxWidth > 0, maxHeight > 0 else {
            return CGSize(width: 300, height: 300 / targetAspect)
        }
        let byWidth = CGSize(width: maxWidth, height: maxWidth / targetAspect)
        if byWidth.height <= maxHeight {
            return byWidth
        }
        return CGSize(width: maxHeight * targetAspect, height: maxHeight)
    }

    private func clampOffset(cropSize: CGSize) {
        let sourceAspect = sourceImage.size.width / sourceImage.size.height
        let cropAspect = cropSize.width / cropSize.height

        let baseW: CGFloat
        let baseH: CGFloat
        if sourceAspect > cropAspect {
            baseH = cropSize.height
            baseW = baseH * sourceAspect
        } else {
            baseW = cropSize.width
            baseH = baseW / sourceAspect
        }

        let scaledW = baseW * scale
        let scaledH = baseH * scale

        let maxOffsetX = max(0, (scaledW - cropSize.width) / 2)
        let maxOffsetY = max(0, (scaledH - cropSize.height) / 2)

        offset.width = min(max(offset.width, -maxOffsetX), maxOffsetX)
        offset.height = min(max(offset.height, -maxOffsetY), maxOffsetY)
    }

    private func renderCrop() -> UIImage? {
        guard cropSize != .zero else { return nil }
        let targetSize = CGSize(width: 1536, height: 969)

        let sourceAspect = sourceImage.size.width / sourceImage.size.height
        let cropAspect = cropSize.width / cropSize.height

        let baseW: CGFloat
        let baseH: CGFloat
        if sourceAspect > cropAspect {
            baseH = cropSize.height
            baseW = baseH * sourceAspect
        } else {
            baseW = cropSize.width
            baseH = baseW / sourceAspect
        }

        let scaledW = baseW * scale
        let scaledH = baseH * scale
        let drawnLeft = (cropSize.width - scaledW) / 2 + offset.width
        let drawnTop = (cropSize.height - scaledH) / 2 + offset.height

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        let renderer = UIGraphicsImageRenderer(size: targetSize, format: format)
        return renderer.image { ctx in
            let targetScale = targetSize.width / cropSize.width
            ctx.cgContext.scaleBy(x: targetScale, y: targetScale)
            sourceImage.draw(in: CGRect(x: drawnLeft, y: drawnTop, width: scaledW, height: scaledH))
        }
    }
}