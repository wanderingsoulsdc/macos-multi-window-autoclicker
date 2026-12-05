import SwiftUI

struct WorkbenchSidebar: View {
    @ObservedObject var model: WorkspaceModel
    @Environment(\.colorScheme) private var scheme
    private var palette: WorkbenchPalette { WorkbenchPalette(scheme: scheme) }

    var body: some View {
        GeometryReader { geometry in
            VStack(alignment: .leading, spacing: 0) {
                plans(maxHeight: min(geometry.size.height * 0.36, 250))
                Rectangle().fill(palette.line).frame(height: 1)
                targets.frame(maxHeight: .infinity)
                Rectangle().fill(palette.line).frame(height: 1)
                allTaskControls
            }
        }
        .background(palette.pane)
    }

    private func plans(maxHeight: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("窗口方案").font(.callout.weight(.semibold))
                Spacer()
                Button { model.newPlan() } label: {
                    Image(systemName: "plus").frame(width: 22, height: 20)
                }
                .buttonStyle(.borderless).help("新增窗口标签").accessibilityLabel("新增窗口标签")
            }
            ScrollViewReader { scroll in
                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(model.sessions) { session in
                            sessionRow(session).id(session.id)
                        }
                    }
                }
                .frame(height: min(maxHeight, CGFloat(model.sessions.count * 54 - 4)))
                .defaultScrollAnchor(.top)
                .onAppear { scroll.scrollTo(model.selectedSessionID) }
                .onChange(of: model.selectedSessionID) { _, id in scroll.scrollTo(id) }
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 12)
    }

    private func sessionRow(_ session: WindowSession) -> some View {
        let selected = session.id == model.selectedSessionID
        return HStack(spacing: 3) {
            Button { model.selectSession(session.id) } label: {
                HStack(spacing: 8) {
                    Image(systemName: session.plan.windowCoordinates ? "macwindow" : "display")
                        .font(.system(size: 13, weight: .medium)).frame(width: 20)
                        .foregroundStyle(selected ? palette.accent : palette.muted)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(session.label).font(.callout.weight(selected ? .semibold : .medium))
                            .lineLimit(1)
                        HStack(spacing: 4) {
                            Circle().fill(palette.status(session.engine.state)).frame(width: 5, height: 5)
                            Text(session.subtitle).lineLimit(1).monospacedDigit()
                        }
                        .font(.caption2).foregroundStyle(palette.status(session.engine.state))
                    }
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, minHeight: 50, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(session.label)
            .accessibilityLabel("切换标签：" + session.label)
            .accessibilityValue(session.subtitle)
            .accessibilityAddTraits(selected ? [.isSelected] : [])
            Button { model.requestClose(session.id) } label: {
                Image(systemName: "xmark").font(.system(size: 9, weight: .semibold)).frame(width: 20, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain).foregroundStyle(palette.muted)
            .help("关闭标签").accessibilityLabel("关闭标签：" + session.label)
        }
        .padding(.horizontal, 8)
        .background(selected ? palette.selected : Color.clear, in: RoundedRectangle(cornerRadius: 8))
    }

    private var targets: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("操作目标").font(.callout.weight(.semibold))
                Spacer()
                Button { model.refreshWindows() } label: {
                    Image(systemName: "arrow.clockwise").frame(width: 22, height: 20)
                }
                .buttonStyle(.borderless).help("刷新窗口列表").accessibilityLabel("刷新窗口列表")
                .disabled(model.refreshing)
            }
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(palette.muted)
                TextField("搜索应用或窗口", text: $model.query).textFieldStyle(.plain)
            }
            .padding(7)
            .background(palette.lifted, in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(palette.line))
            ScrollView {
                LazyVStack(spacing: 3) {
                    targetButton(owner: "整个屏幕", title: "使用屏幕坐标", icon: nil, symbol: "display",
                                 selected: !model.plan.windowCoordinates) { model.choose(nil) }
                    ForEach(model.filteredWindows) { window in
                        targetButton(owner: window.owner, title: window.label,
                                     icon: NSRunningApplication(processIdentifier: window.pid)?.icon,
                                     symbol: "macwindow", selected: model.target?.id == window.id && model.plan.windowCoordinates) {
                            model.choose(window)
                        }
                    }
                    if model.filteredWindows.isEmpty {
                        Text(model.refreshing ? "正在查找窗口…" : "没有匹配的窗口。")
                            .font(.caption).foregroundStyle(palette.muted).padding(.vertical, 14)
                    }
                }
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 11)
    }

    private func targetButton(owner: String, title: String, icon: NSImage?, symbol: String,
                              selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Group {
                    if let icon { Image(nsImage: icon).resizable().scaledToFit() }
                    else { Image(systemName: symbol).font(.system(size: 14)).foregroundStyle(palette.muted) }
                }.frame(width: 23, height: 23).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(owner).font(.callout.weight(.medium)).lineLimit(1)
                    Text(title).font(.caption2).foregroundStyle(palette.muted).lineLimit(1)
                }
                Spacer(minLength: 0)
                if selected {
                    Image(systemName: "checkmark").font(.caption.weight(.semibold)).foregroundStyle(palette.accent)
                }
            }
            .padding(.horizontal, 7).padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? palette.selected : Color.clear, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(owner + " · " + title)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }

    private var allTaskControls: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(model.busyCount == 0 ? "暂无运行中的任务" : "\(model.busyCount) 个任务待执行或运行中")
                .font(.caption2).foregroundStyle(palette.muted)
            HStack(spacing: 6) {
                Button(model.allPaused ? "全部继续" : "全部暂停") { model.togglePauseAll() }
                Button("全部停止", role: .destructive) { model.stopAll() }
            }
            .controlSize(.small).disabled(model.busyCount == 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12).padding(.vertical, 11)
    }
}
