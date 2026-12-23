import RasatCore
import SwiftUI

struct HeatPage: View {
    @Environment(Observatory.self) private var model

    var body: some View {
        @Bindable var model = model
        PageFrame("Isı", subtitle: subtitle) {
            PressureScale(pressure: model.thermal.pressure)
            StripRecorder(lanes: [
                model.lane("CPU, en sıcak nokta", [(.tempCPU, nil)], scale: .temperature),
                model.lane("GPU, en sıcak nokta", [(.tempGPU, nil)], scale: .temperature),
                model.lane("SSD ve pil", [(.tempSSD, "SSD"), (.tempBattery, "Pil")], scale: .temperature),
                model.lane("Sistem gücü", [(.powerSystem, nil)], scale: .automatic(minimum: 10)),
            ], domain: model.liveDomain, step: model.liveStep)
            Topic("Sensör grupları", note: "Çizgi, Rasat açıldığından beri görülen en düşük ve en yüksek değeri gösterir. Nokta şimdiki grup ortalaması, kısa çentik oturum ortalamasıdır.") {
                VStack(spacing: 0) {
                    ForEach(Sensor.Group.allCases.filter { $0 != .derived }, id: \.self) { SensorGroupRow(group: $0) }
                    HeatAxis()
                }
            }
            Topic("Ham sensör listesi", note: "\"Türetilmiş\" grubundaki SMC anahtarları ham değere sabit sayı ekler ya da kısa süreli tepeyi tutar. Başka uygulamalar bunları gösterebilir, bu yüzden 5–8° daha yüksek değerler görebilirsin.") {
                if model.showsAllSensors { SensorTable() }
            } trailing: {
                Toggle("Göster", isOn: $model.showsAllSensors).toggleStyle(.switch).controlSize(.small)
            }
        }
    }

    private var subtitle: String {
        if let fans = model.thermal.fans, !fans.isEmpty {
            return "Fanlı soğutma: " + fans.map { "\(Format.count(Int($0.rpm))) dev/dk" }.joined(separator: ", ")
        }
        return "Bu Mac'te fan yok. Isı kasadan pasif olarak atılır, bu yüzden uzun yükte hız düşebilir."
    }
}

private struct PressureScale: View {
    var pressure: ThermalPressure?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("Termal baskı").font(.system(size: 15, weight: .semibold)).foregroundStyle(Ink.text)
                Text(pressure?.title ?? "Okunamıyor").font(.reading(22)).foregroundStyle(pressure.map(Ink.pressure) ?? Ink.muted)
            }
            HStack(spacing: 3) {
                ForEach(ThermalPressure.allCases, id: \.self) { level in
                    VStack(alignment: .leading, spacing: 5) {
                        Rectangle().fill(level <= (pressure ?? .nominal) && pressure != nil ? Ink.pressure(level) : Ink.sunken).frame(height: 8)
                        Text(level.title).font(level == pressure ? .labelStrong : .label).foregroundStyle(level == pressure ? Ink.text : Ink.muted)
                    }
                }
            }
            Text(pressure?.meaning ?? "Sistem bu bilgiyi yayımlamıyor.").font(.system(size: 13)).foregroundStyle(Ink.muted)
        }
        .accessibilityElement(children: .combine)
    }
}

private enum HeatScale {
    static let range = 20.0...100.0
    static func x(_ celsius: Double, _ width: CGFloat) -> CGFloat {
        CGFloat((min(max(celsius, range.lowerBound), range.upperBound) - range.lowerBound) / (range.upperBound - range.lowerBound)) * width
    }
}

private struct SensorGroupRow: View {
    @Environment(Observatory.self) private var model
    var group: Sensor.Group

    var body: some View {
        let sensors = model.thermal.sensors.filter { $0.group == group }
        if let average = sensors.map(\.value).mean {
            let stats = sensors.compactMap { model.sensorStats[$0.id] }
            let low = stats.map(\.low).min() ?? average, high = stats.map(\.high).max() ?? average
            let mean = stats.map(\.mean).mean ?? average
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(group.title).font(.system(size: 13)).foregroundStyle(Ink.text)
                    Text("\(sensors.count) sensör, \(sensors[0].confidence.label)").font(.small).foregroundStyle(Ink.muted)
                }
                .frame(width: 210, alignment: .leading)
                GeometryReader { g in
                    let mid = g.size.height / 2
                    ZStack(alignment: .topLeading) {
                        ForEach(1..<4) { i in
                            Rectangle().fill(Ink.rule).frame(width: 1).offset(x: g.size.width * CGFloat(i) / 4)
                        }
                        LinearGradient(colors: [Ink.heat(low), Ink.heat((low + high) / 2), Ink.heat(high)], startPoint: .leading, endPoint: .trailing)
                            .frame(width: max(3, HeatScale.x(high, g.size.width) - HeatScale.x(low, g.size.width)), height: 6)
                            .clipShape(RoundedRectangle(cornerRadius: 3))
                            .offset(x: HeatScale.x(low, g.size.width), y: mid - 3)
                        Rectangle().fill(Ink.text).frame(width: 1.5, height: 14).offset(x: HeatScale.x(mean, g.size.width), y: mid - 7)
                        Circle().fill(Ink.heat(average)).stroke(Ink.canvas, lineWidth: 2).frame(width: 14, height: 14)
                            .offset(x: HeatScale.x(average, g.size.width) - 7, y: mid - 7)
                    }
                }
                Reading(Format.celsius(average, digits: 1), size: 20).frame(width: 64, alignment: .trailing)
                HStack(spacing: 10) {
                    stat("en az", low); stat("ort.", mean); stat("en çok", high)
                }
                .frame(width: 150)
            }
            .frame(height: 46)
            .overlay(alignment: .bottom) { Rectangle().fill(Ink.rule).frame(height: 1) }
            .accessibilityElement(children: .combine)
        }
    }

    private func stat(_ label: String, _ value: Double) -> some View {
        VStack(alignment: .trailing, spacing: 0) {
            Text(label).font(.system(size: 10)).foregroundStyle(Ink.muted)
            Text(Format.celsius(value)).font(.reading(13)).foregroundStyle(Ink.text)
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
    }
}

private struct HeatAxis: View {
    var body: some View {
        HStack(spacing: 16) {
            Color.clear.frame(width: 210, height: 1)
            HStack(spacing: 0) {
                ForEach([20, 40, 60, 80], id: \.self) { Text("\($0)°").frame(maxWidth: .infinity, alignment: .leading) }
            }
            Color.clear.frame(width: 230, height: 1)
        }
        .font(.reading(10.5, .regular)).foregroundStyle(Ink.muted).padding(.top, 5)
        .accessibilityHidden(true)
    }
}

private struct SensorTable: View {
    @Environment(Observatory.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            ForEach(Sensor.Group.allCases, id: \.self) { group in
                let sensors = model.thermal.sensors.filter { $0.group == group }
                if !sensors.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(group.title).font(.labelStrong).foregroundStyle(Ink.text)
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 168), spacing: 20)], spacing: 0) {
                            ForEach(sensors) { s in
                                HStack {
                                    Text(s.id).font(.system(size: 11, design: .monospaced)).foregroundStyle(Ink.muted).lineLimit(1)
                                    Spacer()
                                    Text(Format.celsius(s.value, digits: 1)).font(.reading(13)).foregroundStyle(Ink.text)
                                }
                                .padding(.vertical, 4)
                                .overlay(alignment: .bottom) { Rectangle().fill(Ink.rule).frame(height: 1) }
                                .help("\(s.source), \(s.confidence.label)")
                            }
                        }
                    }
                }
            }
        }
    }
}
