import PhotosUI
import SwiftUI
import UIKit

enum FeedbackConfig {
    static let endpoint = URL(string: "https://apps.air.build/v1/ingest/feedback")!
    static let appKey = "ak_production_9Y1U-eqU6ANVOdUgoaotJ-AajOFvnF2Yyc2XQRc2FSs"
    static let crashEndpoint = "https://apps.air.build/v1/ingest/crashes"
    static let teamID: String? = nil
    static let maximumImages = 4
}

enum FeedbackClient {
    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    @MainActor
    static func send(message: String, images: [UIImage]) async throws {
        let info = Bundle.main.infoDictionary ?? [:]
        let body: [String: Any] = [
            "message": message,
            "appVersion": info["CFBundleShortVersionString"] as? String ?? "",
            "appBuild": info["CFBundleVersion"] as? String ?? "",
            "deviceModel": deviceModel,
            "osVersion": "\(UIDevice.current.systemName) \(UIDevice.current.systemVersion)",
            "locale": Locale.current.identifier,
            "images": images.prefix(FeedbackConfig.maximumImages).compactMap { image -> [String: String]? in
                guard let data = jpegData(image) else { return nil }
                return ["mediaType": "image/jpeg", "data": data.base64EncodedString()]
            },
        ]

        var request = URLRequest(url: FeedbackConfig.endpoint)
        request.httpMethod = "POST"
        request.setValue("Bearer \(FeedbackConfig.appKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let bytes = try JSONSerialization.data(withJSONObject: body)
        request.httpBody = bytes
        request.timeoutInterval = 60
        let proof = await AirDeviceProof.headers(
            for: bytes, endpoint: FeedbackConfig.endpoint, appKey: FeedbackConfig.appKey, teamID: FeedbackConfig.teamID
        )
        for (name, value) in proof {
            request.setValue(value, forHTTPHeaderField: name)
        }

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw Failure(message: "未收到服务器响应。")
        }
        if !proof.isEmpty {
            await AirDeviceProof.handle(status: http.value(forHTTPHeaderField: "X-Attest-Status"))
        }
        guard (200 ..< 300).contains(http.statusCode) else {
            let reason = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["reason"] as? String
            throw Failure(message: reason ?? "提交失败（状态码 \(http.statusCode)）。")
        }
        if let receipt = try? JSONDecoder().decode(Receipt.self, from: data) {
            SentFeedback.remember(id: receipt.id, message: message)
        }
    }

    static func done(among ids: [UUID]) async throws -> Set<UUID> {
        var request = URLRequest(url: FeedbackConfig.endpoint.appending(path: "status"))
        request.httpMethod = "POST"
        request.setValue("Bearer \(FeedbackConfig.appKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(["ids": ids])
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw Failure(message: "无法获取反馈状态。")
        }
        let statuses = try JSONDecoder().decode(Statuses.self, from: data)
        return Set(statuses.items.filter { $0.status == "done" }.map(\.id))
    }

    private struct Receipt: Decodable {
        let id: UUID
    }

    private struct Statuses: Decodable {
        struct Item: Decodable {
            let id: UUID
            let status: String
        }
        let items: [Item]
    }

    private static func jpegData(_ image: UIImage) -> Data? {
        let longest = max(image.size.width, image.size.height)
        let scale = min(1, 2048 / max(longest, 1))
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let scaled = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
        return scaled.jpegData(compressionQuality: 0.8)
    }

    private static var deviceModel: String {
        var system = utsname()
        uname(&system)
        return withUnsafeBytes(of: &system.machine) { buffer in
            String(decoding: buffer.prefix { $0 != 0 }, as: UTF8.self)
        }
    }
}

struct SentFeedback: Codable, Identifiable {
    let id: UUID
    let message: String
    let sentAt: Date
    var isDone = false

    private static let maximumCount = 50
    private static let defaultsKey = "AppFeedback.sent"

    @MainActor
    static var all: [SentFeedback] {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey) else { return [] }
        return (try? JSONDecoder().decode([SentFeedback].self, from: data)) ?? []
    }

    @MainActor
    static func remember(id: UUID, message: String) {
        let summary = message.trimmingCharacters(in: .whitespacesAndNewlines).prefix(200)
        store([SentFeedback(id: id, message: String(summary), sentAt: .now)] + all)
    }

    @MainActor
    static func refresh() async throws {
        let ids = all.map(\.id)
        guard !ids.isEmpty else { return }
        let done = try await FeedbackClient.done(among: ids)
        store(all.map { entry in
            var entry = entry
            if ids.contains(entry.id) { entry.isDone = done.contains(entry.id) }
            return entry
        })
    }

    @MainActor
    private static func store(_ entries: [SentFeedback]) {
        guard let data = try? JSONEncoder().encode(Array(entries.prefix(maximumCount))) else { return }
        UserDefaults.standard.set(data, forKey: defaultsKey)
    }
}

struct SentFeedbackView: View {
    @State private var entries = SentFeedback.all

    var body: some View {
        List(entries) { entry in
            VStack(alignment: .leading, spacing: 4) {
                if entry.message.isEmpty {
                    Text("截图反馈")
                } else {
                    Text(entry.message).lineLimit(3)
                }
                HStack {
                    Text(entry.sentAt, style: .date)
                    Spacer()
                    Text(entry.isDone ? "已处理" : "已发送")
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
        }
        .navigationTitle("已发送反馈")
        .navigationBarTitleDisplayMode(.inline)
        .task { await refresh() }
        .refreshable { await refresh() }
    }

    private func refresh() async {
        try? await SentFeedback.refresh()
        entries = SentFeedback.all
    }
}

struct FeedbackView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var hasSentFeedback = !SentFeedback.all.isEmpty
    @State private var message = ""
    @State private var pickerItems: [PhotosPickerItem] = []
    @State private var images: [UIImage] = []
    @State private var sending = false
    @State private var failure: String?
    @State private var sent = false

    private var canSend: Bool {
        !sending && (!message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !images.isEmpty)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("遇到什么问题，或者希望改进哪里？", text: $message, axis: .vertical)
                        .lineLimit(5 ... 12)
                }
                Section {
                    if !images.isEmpty {
                        ScrollView(.horizontal) {
                            HStack(spacing: 8) {
                                ForEach(images.indices, id: \.self) { index in
                                    Image(uiImage: images[index])
                                        .resizable()
                                        .scaledToFill()
                                        .frame(width: 72, height: 72)
                                        .clipShape(RoundedRectangle(cornerRadius: 8))
                                        .overlay(alignment: .topTrailing) {
                                            Button {
                                                images.remove(at: index)
                                                pickerItems = []
                                            } label: {
                                                Image(systemName: "xmark.circle.fill")
                                                    .symbolRenderingMode(.palette)
                                                    .foregroundStyle(.white, .black.opacity(0.6))
                                            }
                                            .padding(4)
                                        }
                                }
                            }
                        }
                        .scrollIndicators(.hidden)
                    }
                    PhotosPicker(
                        selection: $pickerItems,
                        maxSelectionCount: FeedbackConfig.maximumImages - images.count,
                        matching: .images
                    ) {
                        Label("添加截图", systemImage: "photo.on.rectangle")
                    }
                    .disabled(images.count >= FeedbackConfig.maximumImages)
                } footer: {
                    Text("最多附带 \(FeedbackConfig.maximumImages) 张截图，并附带版本号与设备型号。")
                }
                if let failure {
                    Section {
                        Text(failure).foregroundStyle(.red)
                    }
                }
                if hasSentFeedback {
                    Section {
                        NavigationLink("已发送反馈") { SentFeedbackView() }
                            .disabled(sending)
                    }
                }
            }
            .navigationTitle("意见反馈")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }.disabled(sending)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if sending {
                        ProgressView()
                    } else {
                        Button("发送") { send() }.disabled(!canSend)
                    }
                }
            }
            .onChange(of: pickerItems) { _, items in
                Task { await load(items) }
            }
            .alert("感谢反馈", isPresented: $sent) {
                Button("完成") { dismiss() }
            } message: {
                Text("你的反馈已收到。")
            }
            .interactiveDismissDisabled(sending)
        }
    }

    private func load(_ items: [PhotosPickerItem]) async {
        for item in items {
            guard images.count < FeedbackConfig.maximumImages,
                  let data = try? await item.loadTransferable(type: Data.self),
                  let image = UIImage(data: data)
            else { continue }
            images.append(image)
        }
        pickerItems = []
    }

    private func send() {
        sending = true
        failure = nil
        Task {
            do {
                try await FeedbackClient.send(message: message, images: images)
                sent = true
            } catch {
                failure = error.localizedDescription
            }
            sending = false
        }
    }
}
