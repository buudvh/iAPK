import SwiftUI
import UIKit

struct LogConsoleView: View {
    @EnvironmentObject private var appState: AppState

    @State private var searchText = ""
    @State private var minPriority: Int32 = 3
    @State private var shareURL: URL?
    @State private var showShareSheet = false

    private var filteredLogs: [LogEntry] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return appState.logs.filter { entry in
            entry.priority >= minPriority && (
                q.isEmpty
                || entry.tag.lowercased().contains(q)
                || entry.message.lowercased().contains(q)
            )
        }
    }

    var body: some View {
        NavigationView {
            VStack(spacing: 0) {
                Picker("Mức độ", selection: $minPriority) {
                    Text("Debug+").tag(Int32(3))
                    Text("Info+").tag(Int32(4))
                    Text("Warn+").tag(Int32(5))
                    Text("Error").tag(Int32(6))
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)

                if filteredLogs.isEmpty {
                    VStack(spacing: 10) {
                        Spacer()
                        Image(systemName: "terminal")
                            .font(.system(size: 36))
                            .foregroundColor(.secondary)
                        Text("Chưa có nhật ký Logcat")
                            .font(.headline)
                        Text("Nhật ký hoạt động của Android 11 và các file APK sẽ hiển thị trực tiếp tại đây.")
                            .font(.footnote)
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 32)
                        Spacer()
                    }
                } else {
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 4) {
                                ForEach(filteredLogs) { entry in
                                    Text(entry.formattedLine)
                                        .font(.system(size: 11.5, design: .monospaced))
                                        .foregroundColor(entry.levelColor)
                                        .textSelection(.enabled)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .id(entry.id)
                                }
                            }
                            .padding(12)
                        }
                        .onChange(of: filteredLogs.count) { _ in
                            if let last = filteredLogs.last {
                                proxy.scrollTo(last.id, anchor: .bottom)
                            }
                        }
                    }
                }
            }
            .background(Color(UIColor.systemGroupedBackground).ignoresSafeArea())
            .navigationTitle("Nhật ký")
            .searchable(text: $searchText, prompt: "Lọc theo tag hoặc nội dung…")
            .toolbar {
                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    Button {
                        if let url = appState.exportLogFileURL() {
                            shareURL = url
                            showShareSheet = true
                        }
                    } label: {
                        Image(systemName: "square.and.arrow.up")
                    }
                    .disabled(appState.logs.isEmpty)

                    Button {
                        // Fallback when the share sheet misbehaves in LiveContainer:
                        // copy the whole log file, paste it wherever needed.
                        if let url = appState.exportLogFileURL(),
                           let text = try? String(contentsOf: url, encoding: .utf8) {
                            UIPasteboard.general.string = text
                            appState.showToast("Đã sao chép toàn bộ log")
                        }
                    } label: {
                        Image(systemName: "doc.on.doc")
                    }
                    .disabled(appState.logs.isEmpty)

                    Button {
                        appState.clearLogs()
                    } label: {
                        Image(systemName: "trash")
                    }
                    .disabled(appState.logs.isEmpty)
                }
            }
            .background {
                ShareSheetPresenter(
                    isPresented: $showShareSheet,
                    items: shareURL.map { [$0] } ?? []
                )
            }
        }
        .navigationViewStyle(.stack)
    }
}

