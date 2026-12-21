import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - model

@MainActor
final class WalletModel: ObservableObject {
    @Published var cards: [WalletCard] = []
    @Published var log: [String] = []
    @Published var busy = false
    @Published var bootstrapping = true
    @Published var bootstrapError: String?
    @Published var showBackups = false
    @Published var showDiagnostics = false

    private let store = CardStore.shared

    func bootstrap() {
        bootstrapping = true
        bootstrapError = nil
        DispatchQueue.global(qos: .userInitiated).async {
            let (ok, detail) = Hotd0g.connectDetail()
            if !ok {
                DispatchQueue.main.async {
                    self.bootstrapError = "Hotd0g chưa active — \(detail). Kiểm tra Diagnostics."
                    self.bootstrapping = false
                }
                return
            }
            do {
                let loaded = try self.store.scan()
                DispatchQueue.main.async {
                    self.cards = loaded
                    self.bootstrapping = false
                }
            } catch {
                DispatchQueue.main.async {
                    self.bootstrapError = error.localizedDescription
                    self.bootstrapping = false
                }
            }
        }
    }

    func appendLog(_ line: String) {
        DispatchQueue.main.async {
            self.log.append(line)
            if self.log.count > 500 { self.log.removeFirst(self.log.count - 500) }
        }
    }

    func readSuffix(card: WalletCard) throws -> String? {
        let s = try store.readSuffix(for: card)
        appendLog("SQLite đọc: serial='\(card.serialNumber)' → '\(s ?? "NULL")'")
        return s
    }

    func apply(to card: WalletCard,
               image: UIImage?,
               newSuffix: String?,
               completion: @escaping (Bool) -> Void) {
        busy = true
        appendLog("─── Apply: \(card.displayName) ───")
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let result = try self.store.apply(
                    pngData: image?.pngData(),
                    to: card,
                    newSuffix: newSuffix
                ) { line in
                    self.appendLog(line)
                }
                self.appendLog("Kết quả: artwork=\(result.artworkChanged ? "đổi" : "giữ")·hash=\(result.artworkHash.prefix(12))·suffix=\(result.suffixChanged ? "'\(result.suffixBefore ?? "NULL")'→'\(result.suffixAfter ?? "NULL")'" : "giữ")")
                let loaded = try self.store.scan()
                self.appendLog("Rescan: \(loaded.count) thẻ")
                DispatchQueue.main.async {
                    self.cards = loaded
                    self.busy = false
                    completion(true)
                }
            } catch {
                self.appendLog("LỖI: \(error.localizedDescription)")
                DispatchQueue.main.async {
                    self.busy = false
                    completion(false)
                }
            }
        }
    }

    func restore(backupID: String, completion: @escaping (Bool) -> Void) {
        busy = true
        appendLog("─── Restore: \(backupID) ───")
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                _ = try self.store.restore(backupID: backupID) { line in
                    self.appendLog(line)
                }
                let loaded = try self.store.scan()
                DispatchQueue.main.async {
                    self.cards = loaded
                    self.busy = false
                    completion(true)
                }
            } catch {
                self.appendLog("Restore LỖI: \(error.localizedDescription)")
                DispatchQueue.main.async {
                    self.busy = false
                    completion(false)
                }
            }
        }
    }

    func snapshot(card: WalletCard, completion: @escaping (Bool) -> Void) {
        busy = true
        appendLog("─── Backup thủ công: \(card.displayName) ───")
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let id = try self.store.snapshot(card: card) { line in
                    self.appendLog(line)
                }
                self.appendLog("Backup xong: \(id)")
                DispatchQueue.main.async {
                    self.busy = false
                    completion(true)
                }
            } catch {
                self.appendLog("Backup LỖI: \(error.localizedDescription)")
                DispatchQueue.main.async {
                    self.busy = false
                    completion(false)
                }
            }
        }
    }

    func diagnostics() -> String {
        store.diagnostics()
    }
}

// MARK: - root

struct ContentView: View {
    @StateObject private var model = WalletModel()

    var body: some View {
        NavigationStack {
            Group {
                if model.bootstrapping {
                    ProgressView("Đang kết nối hotd0g…")
                } else if let err = model.bootstrapError {
                    bootstrapErrorView(err)
                } else if model.cards.isEmpty {
                    Text("Không có thẻ nào trong Ví.")
                        .foregroundColor(.secondary)
                } else {
                    cardListView
                }
            }
            .navigationTitle("Hotd0g Wallet")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Backups") { model.showBackups = true }
                }
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Diagnostics") { model.showDiagnostics = true }
                }
            }
            .sheet(isPresented: $model.showBackups) {
                BackupListView(model: model)
            }
            .sheet(isPresented: $model.showDiagnostics) {
                DiagnosticsView(model: model)
            }
        }
        .onAppear { model.bootstrap() }
    }

    private var cardListView: some View {
        List {
            ForEach(model.cards) { card in
                NavigationLink(destination: CardDetailView(card: card, model: model)) {
                    CardRow(card: card)
                }
            }
        }
    }

    private func bootstrapErrorView(_ msg: String) -> some View {
        VStack(spacing: 16) {
            Image(systemName: "exclamationmark.triangle")
                .font(.largeTitle)
                .foregroundColor(.orange)
            Text(msg)
                .multilineTextAlignment(.center)
                .padding(.horizontal)
            Button("Thử lại") { model.bootstrap() }
                .buttonStyle(.borderedProminent)
        }
    }
}

struct CardRow: View {
    let card: WalletCard

    var body: some View {
        HStack(spacing: 12) {
            if let data = card.thumbnailPNG, let ui = UIImage(data: data) {
                Image(uiImage: ui)
                    .resizable()
                    .aspectRatio(1536.0/969.0, contentMode: .fit)
                    .frame(width: 80)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            } else {
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color.gray.opacity(0.2))
                    .frame(width: 80, height: 50)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(card.displayName).font(.headline).lineLimit(1)
                Text(card.subtitle).font(.caption).foregroundColor(.secondary).lineLimit(1)
            }
        }
        .padding(.vertical, 4)
    }
}

// MARK: - detail

struct CardDetailView: View {
    let card: WalletCard
    @ObservedObject var model: WalletModel

    @State private var sourceImage: UIImage?        // ảnh user chọn (chưa crop)
    @State private var currentArt: UIImage?         // ảnh nền hiện tại của thẻ (full res)
    @State private var cropScale: CGFloat = 1
    @State private var cropOffset: CGSize = .zero
    @State private var lastScale: CGFloat = 1
    @State private var lastOffset: CGSize = .zero
    @State private var suffix: String = ""
    @State private var originalSuffix: String = ""
    @State private var showFilePicker = false
    @State private var showPhotoPicker = false
    @State private var showRebootAlert = false
    @State private var showSnapshotAlert = false
    @State private var errorMessage: String?

    private var hasChanges: Bool {
        sourceImage != nil || suffix != originalSuffix
    }

    private var boxSize: CGSize {
        let w = UIScreen.main.bounds.width - 32
        return CGSize(width: w, height: w * 969.0 / 1536.0)
    }

    var body: some View {
        VStack(spacing: 8) {
            previewArea
            Form {
                Section("4 số/chữ cuối") {
                    HStack {
                        Text("••••").foregroundColor(.secondary)
                        TextField("Nhập số hoặc chữ tuỳ ý", text: $suffix)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                            .onChange(of: suffix) { new in
                                let filtered = String(new.filter { !$0.isNewline })
                                if filtered != new { suffix = filtered }
                            }
                    }
                    Text("Hiện tại: '\(originalSuffix.isEmpty ? "(trống)" : originalSuffix)'")
                        .font(.caption).foregroundColor(.secondary)
                    if card.serialNumber.isEmpty {
                        Text("pass.json không có serialNumber — không đổi được số")
                            .font(.caption).foregroundColor(.orange)
                    }
                }

                Section("Ảnh nền") {
                    Button("Chọn từ file") { showFilePicker = true }
                    Button("Chọn từ thư viện ảnh") { showPhotoPicker = true }
                    if sourceImage != nil {
                        Button("Bỏ ảnh đã chọn", role: .destructive) {
                            sourceImage = nil
                            resetCrop()
                        }
                    }
                }

                Section {
                    Button {
                        applyNow()
                    } label: {
                        HStack {
                            if model.busy { ProgressView() }
                            Text(hasChanges ? "Apply thay đổi" : "Không có thay đổi")
                        }
                    }
                    .disabled(!hasChanges || model.busy)

                    Button {
                        snapshotNow()
                    } label: {
                        Text("Tạo backup ngay (không đổi gì)")
                    }
                    .disabled(model.busy)

                    Button {
                        restoreLatest()
                    } label: {
                        Text("Restore về mặc định (backup gần nhất)")
                    }
                    .disabled(model.busy)
                }

                Section("Log") {
                    ScrollView {
                        Text(model.log.suffix(40).joined(separator: "\n"))
                            .font(.system(.footnote, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                    .frame(maxHeight: 240)
                }
            }
        }
        .navigationTitle(card.displayName)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            loadSuffix()
            loadCurrentArt()
        }
        .fileImporter(
            isPresented: $showFilePicker,
            allowedContentTypes: [.image]
        ) { result in
            switch result {
            case .success(let url):
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                do {
                    let data = try Data(contentsOf: url)
                    if let img = UIImage(data: data) {
                        setSource(img)
                    } else {
                        errorMessage = "File không phải ảnh hợp lệ"
                    }
                } catch {
                    errorMessage = "Không đọc được file: \(error.localizedDescription)"
                }
            case .failure(let error):
                if (error as NSError).code != NSUserCancelledError {
                    errorMessage = error.localizedDescription
                }
            }
        }
        .sheet(isPresented: $showPhotoPicker) {
            PhotoPicker(isPresented: $showPhotoPicker) { img in
                setSource(img)
            }
        }
        .alert("Đã xong", isPresented: $showRebootAlert) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Đã ghi thay đổi. Khởi động lại máy để Ví hiển thị.")
        }
        .alert("Đã lưu backup", isPresented: $showSnapshotAlert) {
            Button("OK", role: .cancel) {}
        }
        .alert("Lỗi", isPresented: .constant(errorMessage != nil)) {
            Button("OK") { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    // MARK: - inline preview + crop

    private var previewArea: some View {
        VStack(spacing: 6) {
            if sourceImage != nil {
                previewCanvas.gesture(cropGesture)
            } else {
                previewCanvas
            }
            if sourceImage != nil {
                HStack(spacing: 10) {
                    Text(String(format: "%.2f×", cropScale))
                        .font(.caption2.monospacedDigit())
                        .foregroundColor(.secondary)
                        .frame(width: 46, alignment: .leading)
                    Slider(value: Binding(
                        get: { Double(cropScale) },
                        set: { v in
                            cropScale = max(1, min(8, CGFloat(v)))
                            clampOffset()
                            lastScale = cropScale
                            lastOffset = cropOffset
                        }
                    ), in: 1...8)
                    Button("Reset") { resetCrop() }
                        .font(.caption)
                }
                .padding(.horizontal, 16)
                Text("Kéo để di chuyển · chụm hoặc kéo thanh để zoom")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
        }
        .padding(.top, 8)
    }

    private var previewCanvas: some View {
        ZStack(alignment: .bottomLeading) {
            Group {
                if let src = sourceImage {
                    Image(uiImage: src)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: boxSize.width, height: boxSize.height)
                        .scaleEffect(cropScale)
                        .offset(cropOffset)
                        .frame(width: boxSize.width, height: boxSize.height)
                        .clipped()
                } else if let art = currentArt {
                    Image(uiImage: art)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: boxSize.width, height: boxSize.height)
                        .clipped()
                } else if let thumb = card.thumbnailPNG, let ui = UIImage(data: thumb) {
                    Image(uiImage: ui)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: boxSize.width, height: boxSize.height)
                        .clipped()
                } else {
                    Color.gray.opacity(0.15)
                        .frame(width: boxSize.width, height: boxSize.height)
                }
            }
            // Số ở góc trái dưới như Ví thật
            Text("•••• \(suffix.isEmpty ? "----" : suffix)")
                .font(.system(size: 15, weight: .semibold, design: .rounded))
                .foregroundColor(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .shadow(color: .black.opacity(0.7), radius: 2, x: 0, y: 1)
                .padding(.horizontal, 12)
                .padding(.bottom, 10)
        }
        .frame(width: boxSize.width, height: boxSize.height)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .contentShape(Rectangle())
    }

    private var cropGesture: some Gesture {
        SimultaneousGesture(
            DragGesture(minimumDistance: 0)
                .onChanged { v in
                    cropOffset = CGSize(width: lastOffset.width + v.translation.width,
                                        height: lastOffset.height + v.translation.height)
                }
                .onEnded { _ in
                    clampOffset()
                    lastOffset = cropOffset
                },
            MagnificationGesture()
                .onChanged { v in
                    cropScale = max(1, min(8, lastScale * v))
                }
                .onEnded { _ in
                    lastScale = cropScale
                    clampOffset()
                    lastOffset = cropOffset
                }
        )
    }

    private func clampOffset() {
        guard let src = sourceImage else {
            cropOffset = .zero
            return
        }
        let w = boxSize.width, h = boxSize.height
        let sa = src.size.width / src.size.height
        let ca = w / h
        var bw: CGFloat, bh: CGFloat
        if sa > ca { bh = h; bw = h * sa } else { bw = w; bh = w / sa }
        let sw = bw * cropScale, sh = bh * cropScale
        let maxX = max(0, (sw - w) / 2)
        let maxY = max(0, (sh - h) / 2)
        cropOffset.width = min(max(cropOffset.width, -maxX), maxX)
        cropOffset.height = min(max(cropOffset.height, -maxY), maxY)
    }

    private func resetCrop() {
        cropScale = 1
        cropOffset = .zero
        lastScale = 1
        lastOffset = .zero
    }

    private func setSource(_ img: UIImage) {
        sourceImage = img
        resetCrop()
    }

    private func renderCropped() -> UIImage? {
        guard let src = sourceImage else { return nil }
        let w = boxSize.width, h = boxSize.height
        let sa = src.size.width / src.size.height
        let ca = w / h
        var bw: CGFloat, bh: CGFloat
        if sa > ca { bh = h; bw = h * sa } else { bw = w; bh = w / sa }
        let sw = bw * cropScale, sh = bh * cropScale
        let left = (w - sw) / 2 + cropOffset.width
        let top = (h - sh) / 2 + cropOffset.height
        let target = CGSize(width: 1536, height: 969)
        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = 1
        return UIGraphicsImageRenderer(size: target, format: fmt).image { ctx in
            let s = target.width / w
            ctx.cgContext.scaleBy(x: s, y: s)
            src.draw(in: CGRect(x: left, y: top, width: sw, height: sh))
        }
    }

    // MARK: - load

    private func loadSuffix() {
        do {
            let s = try model.readSuffix(card: card)
            suffix = s ?? ""
            originalSuffix = s ?? ""
        } catch {
            model.appendLog("readSuffix: \(error.localizedDescription)")
        }
    }

    private func loadCurrentArt() {
        let c = card
        DispatchQueue.global(qos: .userInitiated).async {
            let img = CardStore.shared.artworkImage(for: c)
            DispatchQueue.main.async {
                currentArt = img
            }
        }
    }

    // MARK: - actions

    private func applyNow() {
        let hasImage = sourceImage != nil
        let suffixChanged = suffix != originalSuffix
        guard hasImage || suffixChanged else {
            errorMessage = "Không có thay đổi nào để apply"
            return
        }
        let cropped: UIImage? = hasImage ? renderCropped() : nil
        let newSuffix: String? = suffixChanged ? suffix : nil
        model.apply(to: card, image: cropped, newSuffix: newSuffix) { ok in
            if ok {
                originalSuffix = suffix
                sourceImage = nil
                resetCrop()
                loadSuffix()
                loadCurrentArt()
                showRebootAlert = true
            }
        }
    }

    private func snapshotNow() {
        model.snapshot(card: card) { ok in
            if ok { showSnapshotAlert = true }
        }
    }

    private func restoreLatest() {
        let backups = CardStore.shared.backups().filter { $0.cardID == card.id }
        guard let latest = backups.first else {
            errorMessage = "Không có backup nào cho thẻ này"
            return
        }
        model.restore(backupID: latest.id) { ok in
            if ok {
                loadSuffix()
                loadCurrentArt()
                showRebootAlert = true
            }
        }
    }
}

// MARK: - backups

struct BackupListView: View {
    @ObservedObject var model: WalletModel
    @Environment(\.dismiss) private var dismiss
    @State private var pending: BackupEntry?
    @State private var reloadTick = 0

    var body: some View {
        NavigationStack {
            let backups = CardStore.shared.backups()
            Group {
                if backups.isEmpty {
                    Text("Chưa có bản sao lưu nào.")
                        .foregroundColor(.secondary)
                } else {
                    List(backups) { b in
                        Button {
                            pending = b
                        } label: {
                            row(b)
                        }
                        .buttonStyle(.plain)
                        .swipeActions {
                            Button(role: .destructive) {
                                CardStore.shared.deleteBackup(backupID: b.id)
                                reloadTick += 1
                            } label: {
                                Label("Xoá", systemImage: "trash")
                            }
                        }
                    }
                    .id(reloadTick)
                }
            }
            .navigationTitle("Bản sao lưu")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Đóng") { dismiss() }
                }
            }
            .confirmationDialog(
                "Khôi phục bản sao lưu này?",
                isPresented: Binding(
                    get: { pending != nil },
                    set: { if !$0 { pending = nil } }
                ),
                titleVisibility: .visible
            ) {
                if let b = pending {
                    Button("Khôi phục: \(b.cardName)") {
                        let id = b.id
                        pending = nil
                        model.restore(backupID: id) { ok in
                            if ok { dismiss() }
                        }
                    }
                }
                Button("Huỷ", role: .cancel) { pending = nil }
            } message: {
                if let b = pending {
                    Text("\(b.id)\n\(b.fileCount) file · \(b.createdAt.formatted(date: .abbreviated, time: .shortened))")
                }
            }
        }
    }

    private func row(_ b: BackupEntry) -> some View {
        HStack(spacing: 12) {
            if let img = CardStore.shared.backupArtwork(backupID: b.id) {
                Image(uiImage: img)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 88, height: 56)
                    .clipped()
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            } else {
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color.gray.opacity(0.2))
                    .frame(width: 88, height: 56)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(b.cardName).font(.headline).lineLimit(1).foregroundColor(.primary)
                Text("\(b.fileCount) file · \(b.direction)").font(.caption).foregroundColor(.secondary)
                Text(b.createdAt, style: .date).font(.caption2).foregroundColor(.secondary)
            }
            Spacer()
            Image(systemName: "arrow.uturn.backward.circle")
                .foregroundColor(.accentColor)
        }
        .contentShape(Rectangle())
    }
}

// MARK: - diagnostics

struct DiagnosticsView: View {
    @ObservedObject var model: WalletModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                Text(model.diagnostics())
                    .font(.system(.footnote, design: .monospaced))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
                    .textSelection(.enabled)
            }
            .navigationTitle("Diagnostics")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Đóng") { dismiss() }
                }
            }
        }
    }
}