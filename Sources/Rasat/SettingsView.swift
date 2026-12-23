import RasatCore
import ServiceManagement
import SwiftUI

struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralSettings().tabItem { Label("Genel", systemImage: "gearshape") }
            RuleSettings().tabItem { Label("Gözlemler", systemImage: "text.magnifyingglass") }
            DataSettings().tabItem { Label("Veri", systemImage: "internaldrive") }
        }
        .frame(width: 600, height: 520)
    }
}

private struct GeneralSettings: View {
    @Environment(Observatory.self) private var model
    @State private var preferences = Preferences.shared
    @State private var opensAtLogin = SMAppService.mainApp.status == .enabled
    @State private var loginError: String?

    var body: some View {
        Form {
            SwiftUI.Section("Görünüm") {
                Picker("Tema", selection: $preferences.appearance) { ForEach(Preferences.Appearance.allCases) { Text($0.title).tag($0) } }
                    .onChange(of: preferences.appearance) { NSApp.appearance = preferences.appearance.nsAppearance }
            }
            SwiftUI.Section("Ölçüm") {
                Picker("Pencere açıkken ölçüm aralığı", selection: $preferences.interval) {
                    Text("1 saniye").tag(1.0); Text("2 saniye").tag(2.0); Text("5 saniye").tag(5.0)
                }
                .onChange(of: preferences.interval) { Task { await model.sampler.setInterval(preferences.interval) } }
                Text("Pencere görünmüyorken Rasat 5 saniyede bir ölçer ve çizim yapmaz.").font(.caption).foregroundStyle(.secondary)
            }
            SwiftUI.Section("Menü çubuğu") {
                Toggle("Menü çubuğunda göster", isOn: $preferences.showsMenuBar).onChange(of: preferences.showsMenuBar) { StatusItemController.shared.update() }
                ForEach(Preferences.MenuItem.allCases) { item in
                    Toggle(item.title, isOn: Binding(get: { preferences.menuItems.contains(item) }, set: { isOn in
                        if isOn { preferences.menuItems.insert(item) } else { preferences.menuItems.remove(item) }
                        StatusItemController.shared.update()
                    }))
                    .disabled(!preferences.showsMenuBar)
                }
                Toggle("Pencere kapanınca Dock simgesini gizle", isOn: $preferences.hidesDockIcon).disabled(!preferences.showsMenuBar)
            }
            SwiftUI.Section("Başlangıç") {
                Toggle("Oturum açılınca başlat", isOn: Binding(get: { opensAtLogin }, set: { isOn in
                    do {
                        if isOn { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                        loginError = nil
                    } catch { loginError = "Ayar değiştirilemedi: \(error.localizedDescription)" }
                    opensAtLogin = SMAppService.mainApp.status == .enabled
                }))
                if let loginError { Text(loginError).font(.caption).foregroundStyle(Ink.critical) }
            }
        }
        .formStyle(.grouped)
    }
}

private struct RuleSettings: View {
    @Environment(Observatory.self) private var model
    @State private var preferences = Preferences.shared
    @State private var wasDenied = false

    var body: some View {
        Form {
            SwiftUI.Section {
                Toggle("Bildirim gönder", isOn: Binding(get: { preferences.notifies }, set: { isOn in
                    guard isOn else { preferences.notifies = false; return }
                    Task {
                        preferences.notifies = await Notifier.shared.requestPermission()
                        wasDenied = !preferences.notifies
                    }
                }))
                if wasDenied { Text("macOS bildirim iznini vermedi. Sistem Ayarları > Bildirimler bölümünden açabilirsin.").font(.caption).foregroundStyle(Ink.critical) }
                Text("Aynı gözlem için saatte en fazla bir bildirim gelir.").font(.caption).foregroundStyle(.secondary)
            }
            SwiftUI.Section("Kurallar") { ForEach(RuleID.allCases) { rule(for: $0) } }
            SwiftUI.Section { Button("Varsayılanlara dön") { preferences.rules = RuleSetting.defaults } }
        }
        .formStyle(.grouped)
        .onChange(of: preferences.rules) { Task { await model.sampler.setRules(preferences.rules) } }
    }

    private func rule(for id: RuleID) -> some View {
        let binding = Binding(get: { preferences.rules[id] ?? RuleSetting.defaults[id]! }, set: { preferences.rules[id] = $0 })
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(id.title)
                Spacer()
                Toggle("Bildir", isOn: binding.notifies).toggleStyle(.checkbox).disabled(!binding.wrappedValue.isEnabled || !preferences.notifies)
                Toggle("Etkin", isOn: binding.isEnabled).toggleStyle(.switch).controlSize(.small).labelsHidden().accessibilityLabel("\(id.title) etkin")
            }
            if let t = id.thresholdLabel, binding.wrappedValue.isEnabled {
                Stepper(value: binding.threshold, in: t.range, step: t.step) {
                    Text("\(t.text): \(Format.number(binding.wrappedValue.threshold, digits: t.step < 1 ? 2 : 0)) \(t.unit)").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}

private struct DataSettings: View {
    @Environment(Observatory.self) private var model
    @State private var preferences = Preferences.shared
    @State private var size = 0.0
    @State private var isConfirming = false

    var body: some View {
        Form {
            SwiftUI.Section("Geçmiş") {
                Picker("Saklama süresi", selection: $preferences.retentionDays) {
                    Text("7 gün").tag(7); Text("30 gün").tag(30); Text("90 gün").tag(90); Text("1 yıl").tag(365)
                }
                .onChange(of: preferences.retentionDays) { Task { await model.history.setRetention(days: preferences.retentionDays); await refresh() } }
                Text("10 saniyelik ayrıntı 1 gün, dakikalık özet 7 gün, 15 dakikalık özet seçtiğin süre boyunca saklanır.").font(.caption).foregroundStyle(.secondary)
                LabeledContent("Diskte kapladığı yer", value: Format.storage(size))
                LabeledContent("Konum") {
                    Button("Finder'da göster") { NSWorkspace.shared.activateFileViewerSelecting([HistoryStore.defaultURL]) }
                }
                Button("Tüm geçmişi sil…", role: .destructive) { isConfirming = true }
                    .confirmationDialog("Tüm ölçüm geçmişi silinsin mi?", isPresented: $isConfirming) {
                        Button("Geçmişi sil", role: .destructive) { Task { await model.history.eraseAll(); await refresh() } }
                        Button("Vazgeç", role: .cancel) {}
                    } message: { Text("Bu işlem geri alınamaz. Ayarların değişmez.") }
            }
            SwiftUI.Section("Gizlilik") {
                Text("Rasat internete bağlanmaz, hesap istemez ve veri göndermez. Ölçümler yalnızca bu Mac'te tutulur. Dışa aktarılan raporlarda seri numarası, IP veya MAC adresi yer almaz. En yoğun süreçlerin adları geçmişe kaydedilir ama rapora eklenmez.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
        .task { await refresh() }
    }

    private func refresh() async { size = await model.history.sizeOnDisk() }
}
