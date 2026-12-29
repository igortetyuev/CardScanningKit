import SwiftUI
import UIKit
import VisionKit
import CardScanningKit

struct ContentView: View {
    @State private var scannedCard: ParsedCardDraft?
    @State private var showScanner = false
    @State private var pendingScanImages: [UIImage]?
    @State private var isProcessing = false
    @State private var errorMessage: String?

    var body: some View {
        ZStack {
            Color(uiColor: .systemGroupedBackground).ignoresSafeArea()
            if let scannedCard {
                ResultScreen(card: scannedCard) {
                    self.scannedCard = nil
                }
                .transition(.move(edge: .trailing).combined(with: .opacity))
            } else {
                CaptureScreen(isProcessing: isProcessing, action: startCapture)
                    .transition(.move(edge: .leading).combined(with: .opacity))
            }
            if isProcessing {
                ProcessingOverlay()
            }
        }
        .animation(.easeInOut(duration: 0.25), value: scannedCard?.id)
        .fullScreenCover(isPresented: $showScanner, onDismiss: consumePendingScan) {
            DocumentScannerView { images in
                pendingScanImages = images
                showScanner = false
            } onCancel: {
                showScanner = false
            } onError: { error in
                showScanner = false
                errorMessage = error.localizedDescription
            }
            .ignoresSafeArea()
        }
        .alert("Не удалось распознать карточку", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func startCapture() {
#if targetEnvironment(simulator)
        Task { await scanDemoCard() }
#else
        if VNDocumentCameraViewController.isSupported {
            showScanner = true
        } else {
            errorMessage = "Сканирование документов не поддерживается на этом устройстве."
        }
#endif
    }

    private func consumePendingScan() {
        guard let images = pendingScanImages else { return }
        pendingScanImages = nil
        Task { await scan(images) }
    }

    private func scanDemoCard() async {
        guard let data = DemoCardRenderer.make().imageData,
              let image = UIImage(data: data) else {
            errorMessage = "Не удалось создать демонстрационную карточку."
            return
        }
        await scan([image])
    }

    private func scan(_ images: [UIImage]) async {
        isProcessing = true
        defer { isProcessing = false }
        do {
            let cards = try await BusinessCardScanner.scan(images: images)
            guard let first = cards.first else {
                errorMessage = "Сканер не вернул карточку."
                return
            }
            scannedCard = first
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

private struct CaptureScreen: View {
    let isProcessing: Bool
    let action: () -> Void

    var body: some View {
        VStack(spacing: 28) {
            Spacer()

            ZStack {
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(Color(uiColor: .secondarySystemGroupedBackground))
                    .frame(width: 280, height: 176)
                    .shadow(color: .black.opacity(0.08), radius: 18, y: 8)
                VStack(alignment: .leading, spacing: 12) {
                    Circle()
                        .fill(Color.accentColor.opacity(0.18))
                        .frame(width: 36, height: 36)
                    RoundedRectangle(cornerRadius: 4)
                        .fill(Color.primary.opacity(0.25))
                        .frame(width: 140, height: 10)
                    RoundedRectangle(cornerRadius: 4)
                        .fill(Color.primary.opacity(0.14))
                        .frame(width: 190, height: 8)
                    RoundedRectangle(cornerRadius: 4)
                        .fill(Color.primary.opacity(0.14))
                        .frame(width: 110, height: 8)
                }
                .frame(width: 230, alignment: .leading)
            }

            VStack(spacing: 8) {
                Text("Отсканируйте визитку")
                    .font(.title2.weight(.semibold))
                Text("Поля будут распознаны на устройстве")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            Button(action: action) {
                Label("Сделать фото", systemImage: "camera.fill")
                    .font(.headline)
                    .frame(maxWidth: 260)
                    .padding(.vertical, 14)
            }
            .buttonStyle(.borderedProminent)
            .disabled(isProcessing)

            Spacer()
        }
        .padding(24)
    }
}

private struct ResultScreen: View {
    let card: ParsedCardDraft
    let onBack: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button(action: onBack) {
                    Label("Назад", systemImage: "chevron.left")
                }
                Spacer()
                Text("Распознанные поля")
                    .font(.headline)
                Spacer()
                Color.clear.frame(width: 64, height: 1)
            }
            .padding()

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if let data = card.imageData, let image = UIImage(data: data) {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFit()
                            .frame(maxHeight: 210)
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .shadow(color: .black.opacity(0.1), radius: 10, y: 4)
                    }

                    VStack(spacing: 0) {
                        FieldRow(label: "Имя", value: fullName)
                        FieldRow(label: "Должность", value: card.jobTitle)
                        FieldRow(label: "Компания", value: card.company)
                        FieldRow(label: "Телефон", value: card.phone)
                        FieldRow(label: "Мобильный", value: card.mobile)
                        FieldRow(label: "Факс", value: card.fax)
                        FieldRow(label: "Эл. почта", value: card.email)
                        FieldRow(label: "Сайт", value: card.website)
                        FieldRow(label: "Адрес", value: card.address)
                        FieldRow(label: "Заметки", value: card.notes, isLast: true)
                    }
                    .background(Color(uiColor: .secondarySystemGroupedBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

                    if !card.rawText.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Исходный текст")
                                .font(.headline)
                            Text(card.rawText)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding()
                        .background(Color(uiColor: .secondarySystemGroupedBackground))
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                }
                .padding()
            }
        }
    }

    private var fullName: String {
        "\(card.firstName) \(card.lastName)".trimmingCharacters(in: .whitespaces)
    }
}

private struct FieldRow: View {
    let label: String
    let value: String
    var isLast = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 14) {
                Text(label)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(width: 96, alignment: .leading)
                Text(value.isEmpty ? "—" : value)
                    .font(.body)
                    .foregroundStyle(value.isEmpty ? .tertiary : .primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            if !isLast {
                Divider().padding(.leading, 16)
            }
        }
    }
}

private struct ProcessingOverlay: View {
    var body: some View {
        ZStack {
            Color.black.opacity(0.28).ignoresSafeArea()
            VStack(spacing: 12) {
                ProgressView()
                    .controlSize(.large)
                Text("Чтение визитки…")
                    .font(.subheadline.weight(.medium))
            }
            .padding(24)
            .background(.regularMaterial)
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
    }
}

#Preview {
    ContentView()
}
