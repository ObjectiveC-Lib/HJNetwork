//
//  Widget.swift
//  HJNetworkDemoWidget
//
//  The system decides when it runs. WidgetCenter.reloadTimelines asks for it.
//

import SwiftUI
import WidgetKit

nonisolated struct ResultEntry: TimelineEntry {
    let date: Date
    let lines: [String]
}

nonisolated struct Provider: TimelineProvider {
    func placeholder(in context: Context) -> ResultEntry { ResultEntry(date: .now, lines: ["…"]) }

    func getSnapshot(in context: Context, completion: @escaping (ResultEntry) -> Void) { completion(placeholder(in: context)) }

    func getTimeline(in context: Context, completion: @escaping (Timeline<ResultEntry>) -> Void) {
        nonisolated(unsafe) let completion = completion
        Task { @MainActor in
            let lines = await ExtensionWork.run(as: "小组件", cacheRead: nil)
            completion(Timeline(entries: [ResultEntry(date: .now, lines: lines)], policy: .never))
        }
    }
}

@main
struct ResultWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "result", provider: Provider()) { entry in
            VStack(alignment: .leading) {
                Text("HJNetwork").font(.headline)
                ForEach(entry.lines, id: \.self) { Text($0) }
            }
            .font(.caption2)
            .containerBackground(.background, for: .widget)
        }
        .configurationDisplayName("HJNetwork")
        .description("请求、重试和上传的结果")
        .supportedFamilies([.systemSmall])
    }
}
