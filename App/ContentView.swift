import SwiftUI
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
            do {
                if !Hotd0g.connect() {
                    throw NSError(domain: "Wallet", code: 1,
                                  userInfo: [NSLocalizedDescriptionKey: "Không kết nối được hotd0g"])
                }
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
        guard let passesRoot = store.passesRoot else { return nil }
        let path = passesRoot + "/passes23.sqlite"
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        let sqlite = Passes23Store(dbPath: path)
        return try sqlite.readSuffix(serialNumber: card.serialNumber)
    }

    func apply(to card: WalletCard,
               image: Data,
               newSuffix: String?,
               completion: @escaping (Bool, String?) -> Void) {
        busy = true
        appendLog("Apply → \(card.displayName)")
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let result = try self.store.apply(
                    pngData: image,
                    to: card,
                    newSuffix: newSuffix
                ) { line in
                    self.appendLog(line)
                }
                self.appendLog("Xong: \(result.written) file nền, sha=\(result.artworkHash.prefix(12))")
                let loaded = try self.store.scan()
                DispatchQueue.main.async {
                    self.cards = loaded
                    self.busy = false
                    completion(true, result.backupID)
                }
            } catch {
                self.appendLog("Lỗi: \(error.localizedDescription)")
                DispatchQueue.main.async {
                    self.busy = false
                    completion(false, nil)
                }
            }
        }
    }

    func restore(backupID: String, completion: @escaping (Bool) -> Void) {
        busy = true
        appendLog("Restore → \(backupID)")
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
                self.appendLog("Restore lỗi: \(error.localizedDescription)")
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

    @State private var pickedImage: Data?
    @State private var suffix: String = ""
    @State private var showFilePicker = false
    @State private var showPhotoPicker = false
    @State private var showRebootAlert = false
    @State private var errorMessage: String?

    var body: some View {
        Form {
            Section("Preview") {
                previewView
            }

            Section("4 số cuối") {
                HStack {
                    Text("••••").foregroundColor(.secondary)
                    TextField("1234", text: $suffix)
                        .keyboardType(.numberPad)
                        .onChange(of: suffix) { _, new in
                            let filtered = String(new.filter { $0.isNumber }.prefix(4))
                            if filtered != new { suffix = filtered }
                        }
                }
                if card.serialNumber.isEmpty {
                    Text("pass.json không có serialNumber — không đổi được số")
                        .font(.caption).foregroundColor(.orange)
                }
            }

            Section("Ảnh nền") {
                Button("Chọn từ file") { showFilePicker = true }
                Button("Chọn từ thư viện ảnh") { showPhotoPicker = true }
                if pickedImage != nil {
                    Button("Bỏ ảnh đã chọn", role: .destructive) {
                        pickedImage = nil
                    }
                }
            }

            Section {
                Button {
                    applyNow()
                } label: {
                    HStack {
                        if model.busy { ProgressView() }
                        Text("Apply")
                    }
                }
                .disabled(pickedImage == nil || model.busy)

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
                .frame(maxHeight: 200)
            }
        }
        .navigationTitle(card.displayName)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { loadSuffix() }
        .fileImporter(
            isPresented: $showFilePicker,
            allowedContentTypes: [.image]
        ) { result in
            switch result {
            case .success(let url):
                do {
                    let data = try Data(contentsOf: url)
                    if UIImage(data: data) != nil {
                        pickedImage = data
                    } else {
                        errorMessage = "File không phải ảnh hợp lệ"
                    }
                } catch {
                    errorMessage = error.localizedDescription
                }
            case .failure(let error):
                errorMessage = error.localizedDescription
            }
        }
        .sheet(isPresented: $showPhotoPicker) {
            PhotoPicker(imageData: $pickedImage, isPresented: $showPhotoPicker)
        }
        .alert("Đã xong", isPresented: $showRebootAlert) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Đã đổi nền và số. Khởi động lại máy để Ví hiển thị thay đổi.")
        }
        .alert("Lỗi", isPresented: .constant(errorMessage != nil)) {
            Button("OK") { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private var previewView: some View {
        Group {
            if let data = pickedImage, let ui = UIImage(data: data) {
                cardPreview(image: ui)
            } else if let thumb = card.thumbnailPNG, let ui = UIImage(data: thumb) {
                cardPreview(image: ui)
            } else {
                RoundedRectangle(cornerRadius: 12)
                    .fill(Color.gray.opacity(0.2))
                    .aspectRatio(1536.0/969.0, contentMode: .fit)
            }
        }
    }

    private func cardPreview(image: UIImage) -> some View {
        ZStack(alignment: .bottomTrailing) {
            Image(uiImage: image)
                .resizable()
                .aspectRatio(1536.0/969.0, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 12))
            Text("•••• \(suffix.isEmpty ? "----" : suffix)")
                .font(.system(.caption, design: .monospaced))
                .foregroundColor(.white)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color.black.opacity(0.55))
                .cornerRadius(4)
                .padding(10)
        }
    }

    private func loadSuffix() {
        do {
            let s = try model.readSuffix(card: card)
            suffix = s ?? ""
        } catch {
            model.appendLog("readSuffix: \(error.localizedDescription)")
        }
    }

    private func applyNow() {
        guard let img = pickedImage else { return }
        let newSuffix: String? = suffix.isEmpty ? nil : suffix
        model.apply(to: card, image: img, newSuffix: newSuffix) { ok, _ in
            if ok {
                pickedImage = nil
                showRebootAlert = true
            }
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
                showRebootAlert = true
            }
        }
    }
}

// MARK: - backups

struct BackupListView: View {
    @ObservedObject var model: WalletModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            let backups = CardStore.shared.backups()
            if backups.isEmpty {
                Text("Chưa có backup nào.")
                    .foregroundColor(.secondary)
            } else {
                List(backups) { b in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(b.cardName).font(.headline)
                        Text("\(b.id) · \(b.fileCount) file")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        Text(b.createdAt, style: .date)
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                    .swipeActions {
                        Button(role: .destructive) {
                            CardStore.shared.deleteBackup(backupID: b.id)
                        } label: {
                            Label("Xoá", systemImage: "trash")
                        }
                        Button {
                            model.restore(backupID: b.id) { _ in dismiss() }
                        } label: {
                            Label("Restore", systemImage: "arrow.uturn.backward")
                        }
                        .tint(.blue)
                    }
                }
            }
        }
        .navigationTitle("Backups")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Đóng") { dismiss() }
            }
        }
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