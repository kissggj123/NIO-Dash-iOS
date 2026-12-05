//
//  IOSAboutView.swift
//  wheater
//
//  关于 YumikoToys（iOS 蔚来萌动智能车况看板 & 灵动岛实时助理 🌸🐰✨）
//

import SwiftUI

@MainActor
struct IOSAboutView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var themeService = AnimeThemeService.shared

    // 主题色系（跟随全局主题实时刷新）
    private var sakuraPink: Color { themeService.accentColor() }
    private var lavenderDream: Color { Color(hex: themeService.currentToken.gradientEnd) }
    private var mintCyan: Color { themeService.glowColor() }
    private var pastelYellow: Color { themeService.warmAccentColor() }

    // 动态读取版本号与构建号
    private var appVersion: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)
        ?? (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String)
        ?? "4.8.0"
    }

    private var appBuild: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String)
        ?? (Bundle.main.infoDictionary?["CFBundleVersion"] as? String)
        ?? "2700"
    }

    /// 最新版本亮点一句话：自动从更新日志第一个版本的分类标题汇总，发新版无需手动维护
    private var latestReleaseSummary: String {
        guard let latest = NIOAboutReleases.all.first else { return "查看版本优化记录" }
        let categories = latest.items.map { $0.0 }.joined(separator: " · ")
        return categories.isEmpty ? "查看版本优化记录" : "本版亮点：\(categories)"
    }

    // 交互状态
    @State private var isIconBouncing = false
    @State private var bounceWork = NIOScheduledWork()
    @State private var expandedCredit: String?
    @State private var showReleaseNotesSheet = false
    @State private var showDatingLab = false

    /// item-based sheet：内容闭包直接接收渲染结果，避免首次呈现时 state 未就绪的白屏
    private struct AboutShareImageItem: Identifiable {
        let id = UUID()
        let image: UIImage
    }

    @State private var aboutShareItem: AboutShareImageItem?

    @State private var isRenderingShare = false
    @State private var renderProgress: Double = 0

    /// 渲染关于页分享长图（横版：左栏品牌+最新版日志 / 右栏功勋名录）
    /// 渲染期间显示进度缓冲 HUD；分片循环之间让出主线程刷新进度
    private func renderAboutShareImage() {
        guard !isRenderingShare else { return }
        isRenderingShare = true
        renderProgress = 0
        Task { @MainActor in
            defer { isRenderingShare = false }

            let contentWidth: CGFloat = 1010
            let content = NIOAboutLongShareView()

            // 1. 离屏测量整图真实高度
            let host = UIHostingController(rootView: content)
            let measuredHeight = host.view.sizeThatFits(
                CGSize(width: contentWidth, height: .greatestFiniteMagnitude)
            ).height
            await Task.yield()
            renderProgress = 0.15

            guard measuredHeight > 0 else {
                // 测量失败时退回一次性渲染（兜底）
                let renderer = ImageRenderer(content: content)
                renderer.scale = 2.5
                guard let image = renderer.uiImage else { return }
                renderProgress = 1
                aboutShareItem = AboutShareImageItem(image: image)
                return
            }

            // 2. 内容越高整体分辨率越保守，控制拼接位图的内存占用
            let scale: CGFloat = measuredHeight > 4800 ? 2.0 : 2.5
            let tileHeightPt = min(2200, (8192 / scale).rounded(.down)) // 单片 px 高度远低于纹理上限

            let canvasWidthPx = Int((contentWidth * scale).rounded(.up))
            let canvasHeightPx = Int((measuredHeight * scale).rounded(.up))
            guard
                let canvas = CGContext(
                    data: nil,
                    width: canvasWidthPx,
                    height: canvasHeightPx,
                    bitsPerComponent: 8,
                    bytesPerRow: 0,
                    space: CGColorSpace(name: CGColorSpace.sRGB),
                    bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
                )
            else { return }
            renderProgress = 0.25

            // 3. 分片渲染：偏移内容后裁出对应窗口，逐片绘制进画布
            let tileCount = Int(ceil(measuredHeight / tileHeightPt))
            for index in 0..<tileCount {
                let offset = CGFloat(index) * tileHeightPt
                let sliceHeight = min(tileHeightPt, measuredHeight - offset)

                let tile = content
                    .offset(y: -offset)
                    .frame(width: contentWidth, height: sliceHeight, alignment: .top)
                    .clipped()
                let renderer = ImageRenderer(content: tile)
                renderer.scale = scale
                guard let tileImage = renderer.uiImage?.cgImage else { continue }

                // CGContext 原点在左下角：第 index 片位于 UIKit 坐标系顶部，需翻转 y
                let yInCanvas = CGFloat(canvasHeightPx) - (offset + sliceHeight) * scale
                canvas.draw(
                    tileImage,
                    in: CGRect(x: 0, y: yInCanvas, width: contentWidth * scale, height: sliceHeight * scale)
                )

                // 分片之间让出主线程，刷新进度 HUD
                renderProgress = 0.25 + 0.7 * Double(index + 1) / Double(tileCount)
                await Task.yield()
            }

            guard let stitched = canvas.makeImage() else { return }
            renderProgress = 1
            aboutShareItem = AboutShareImageItem(image: UIImage(cgImage: stitched))
        }
    }

    var body: some View {
        NavigationStack {
            ZStack {
                // 背景深邃暗夜渐变
                animeBackground
                    .ignoresSafeArea()

                ScrollView(showsIndicators: false) {
                    VStack(spacing: 20) {
                        // 1. App 萌神 Hero 头部
                        heroHeader

                        // 2. 蔚来次元愿景卡片
                        visionQuoteCard

                        // 3. 版本更新日志入口卡片
                        releaseNotesEntryCard

                        // 4. Dramatis Personae 功勋名录
                        dramatisPersonaeCard

                        // 5. 神器核心机能矩阵
                        featuresCard

                        // 6. 运行环境与设备信息
                        deviceInfoCard

                        // 底部署名
                        footerSign
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 12)
                    .padding(.bottom, 36)
                    // 全屏呈现时限宽居中
                    .frame(maxWidth: 720)
                    .frame(maxWidth: .infinity)
                }
            }
            .navigationTitle("关于 YumikoToysRR")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(themeService.backgroundPrimary(), for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(sakuraPink)
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        renderAboutShareImage()
                    } label: {
                        Image(systemName: "square.and.arrow.up")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(sakuraPink)
                    }
                    .accessibilityLabel("分享长图")
                }
            }
            .sheet(item: $aboutShareItem) { item in
                VStack(spacing: 16) {
                    Text("关于页长图已生成")
                        .font(.system(size: 14, weight: .bold, design: .rounded))
                        .foregroundStyle(NIOThemePaint.text)
                    ScrollView(showsIndicators: true) {
                        Image(uiImage: item.image)
                            .resizable()
                            .scaledToFit()
                            .clipShape(RoundedRectangle(cornerRadius: 16))
                            .shadow(color: .black.opacity(0.12), radius: 10)
                            .padding(.horizontal, 4)
                    }
                    ShareLink(
                        item: Image(uiImage: item.image),
                        preview: SharePreview("YumikoToysRR · 关于长图", image: Image(uiImage: item.image))
                    ) {
                        Label("保存 / 分享长图", systemImage: "square.and.arrow.up")
                            .font(.system(size: 15, weight: .bold, design: .rounded))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 13)
                            .background(sakuraPink)
                            .clipShape(RoundedRectangle(cornerRadius: 14))
                    }
                }
                .padding(20)
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
            }
            // 渲染进度缓冲 HUD
            .overlay {
                if isRenderingShare {
                    ZStack {
                        Color.black.opacity(0.25).ignoresSafeArea()
                        VStack(spacing: 12) {
                            ProgressView(value: renderProgress)
                                .progressViewStyle(.linear)
                                .tint(sakuraPink)
                                .frame(width: 220)
                            Text("正在渲染分享长图… \(Int(renderProgress * 100))%")
                                .font(.system(size: 12, weight: .semibold, design: .rounded))
                                .foregroundStyle(NIOThemePaint.text)
                        }
                        .padding(.vertical, 20)
                        .padding(.horizontal, 26)
                        .background(
                            RoundedRectangle(cornerRadius: 16)
                                .fill(NIOThemePaint.fillStrong)
                                .shadow(color: .black.opacity(0.2), radius: 16)
                        )
                    }
                    .transition(.opacity)
                }
            }
            .sheet(isPresented: $showReleaseNotesSheet) {
                IOSReleaseNotesView()
            }
            // 实验室以主界面页面呈现（push 进导航栈，系统返回手势返回），不再是弹窗
            .navigationDestination(isPresented: $showDatingLab) {
                NIODatingLabView(showsAsModal: false)
            }
        }
    }

    // MARK: - 1. App 萌神 Hero 头部

    private var heroHeader: some View {
        VStack(spacing: 12) {
            // 可爱兔兔大头像（带点击彩蛋）
            ZStack {
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [sakuraPink.opacity(0.4), lavenderDream.opacity(0.15), Color.clear],
                            center: .center,
                            startRadius: 20,
                            endRadius: 65
                        )
                    )
                    .frame(width: 130, height: 130)

                Circle()
                    .fill(
                        LinearGradient(
                            colors: [sakuraPink, lavenderDream],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: 88, height: 88)
                    .shadow(color: sakuraPink.opacity(0.6), radius: 16)
                    .scaleEffect(isIconBouncing ? 1.15 : 1.0)
                    .animation(.spring(response: 0.3, dampingFraction: 0.5), value: isIconBouncing)

                Text("🐰")
                    .font(.system(size: 48))
                    .scaleEffect(isIconBouncing ? 1.2 : 1.0)
            }
            .onTapGesture {
                let generator = UIImpactFeedbackGenerator(style: .medium)
                generator.impactOccurred()
                isIconBouncing = true
                // 连点时重置上一轮定时器，避免抖动提前复位
                bounceWork.scheduleReplacing(after: 0.25) {
                    isIconBouncing = false
                }
                // 进入恋爱好感度实验室（蜜柑 🍊 × 夏老师 🫧 双人互评）
                // 入口暂时隐藏（功能本体保留）：触发彩蛋后不再自动进入实验室
                // NIODatingVault.markDiscovered()
                // showDatingLab = true
            }

            VStack(spacing: 4) {
                Text("YumikoToysRR for NIO")
                    .font(.system(size: 24, weight: .heavy, design: .rounded))
                    .foregroundStyle(
                        LinearGradient(
                            colors: [NIOThemePaint.text, sakuraPink],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )

                Text("蔚来萌动智能车况看板 & 灵动岛实时助理")
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .foregroundStyle(lavenderDream)

                HStack(spacing: 6) {
                    Text("Version \(appVersion)")
                    Text("•")
                    Text("Build \(appBuild)")
                    Text("•")
                    Text("Live Activity Ready")
                }
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .foregroundStyle(NIOThemePaint.text.opacity(0.55))
                .padding(.top, 2)
            }
        }
        .padding(.vertical, 8)
    }

    // MARK: - 2. 蔚来次元愿景卡片 (专注文档与看板)

    private var visionQuoteCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text("🌟")
                    .font(.system(size: 14))
                Text("“星辰为途，以电为引，千里征程风驰电掣！”")
                    .font(.system(size: 13, weight: .bold, design: .rounded))
                    .foregroundStyle(
                        LinearGradient(
                            colors: [sakuraPink, lavenderDream],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                Spacer()
            }

            Text("YumikoToysRR for NIO 是一个因为蔚来app不好用而重新打造的二次元艺术风智能车况看板与灵动岛实时监控助理。汇聚全维动力电池诊断、低压 12V 蓄电池监控、FOTA 车机固件、车载智能冰箱与空气健康、4 轮胎压温控、停车高精度纠偏寻车导航、座舱高温超强干燥与换电全景财务大屏，让每一次出行与驻车都充满二次元萌动科技之美！")
                .font(.system(size: 11, weight: .regular))
                .foregroundStyle(NIOThemePaint.text.opacity(0.82))
                .lineSpacing(4)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 16)
                .fill(NIOThemePaint.fill)
                .overlay(
                    RoundedRectangle(cornerRadius: 16)
                        .stroke(
                            LinearGradient(
                                colors: [sakuraPink.opacity(0.4), lavenderDream.opacity(0.2)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: 1
                        )
                )
        )
    }

    // MARK: - 3. 版本更新日志入口卡片

    private var releaseNotesEntryCard: some View {
        Button(action: {
            let impact = UIImpactFeedbackGenerator(style: .light)
            impact.impactOccurred()
            showReleaseNotesSheet = true
        }) {
            HStack(spacing: 12) {
                ZStack {
                    Circle()
                        .fill(mintCyan.opacity(0.18))
                        .frame(width: 38, height: 38)
                    Image(systemName: "sparkles.rectangle.stack.fill")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(mintCyan)
                }

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text("版本更新日志")
                            .font(.system(size: 13, weight: .bold, design: .rounded))
                            .foregroundStyle(NIOThemePaint.text)
                        Text("v\(appVersion)")
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(mintCyan.opacity(0.2))
                            .foregroundStyle(mintCyan)
                            .clipShape(Capsule())
                    }
                    // 副标题自动汇总当前最新版本的分类亮点，发新版无需手动改这句
                    Text(latestReleaseSummary)
                        .font(.system(size: 10))
                        .foregroundStyle(NIOThemePaint.text.opacity(0.6))
                        .lineLimit(1)
                }

                Spacer()

                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(NIOThemePaint.text.opacity(0.4))
            }
            .padding(12)
            .background(NIOThemePaint.fill)
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(mintCyan.opacity(0.3), lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    // MARK: - 4. Dramatis Personae 功勋名录

    private var dramatisPersonaeCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("🎭 Dramatis Personae")
                    .font(.system(size: 15, weight: .bold, design: .rounded))
                    .foregroundStyle(NIOThemePaint.text)
                Spacer()
                Text("功勋名录")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(lavenderDream)
            }

            VStack(spacing: 10) {
                ForEach(NIOAboutCredits.all, id: \.roleKey) { credit in
                    creditRow(credit)
                }
            }
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 16)
                .fill(NIOThemePaint.fill)
                .overlay(
                    RoundedRectangle(cornerRadius: 16)
                        .stroke(NIOThemePaint.stroke, lineWidth: 1)
                )
        )
    }

    private func creditRow(_ credit: NIOAboutCredit) -> some View {
        let isExpanded = expandedCredit == credit.roleKey

        return VStack(alignment: .leading, spacing: 6) {
            Button(action: {
                withAnimation(.spring(response: 0.35, dampingFraction: 0.7)) {
                    expandedCredit = isExpanded ? nil : credit.roleKey
                }
            }) {
                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(credit.roleName)
                                .font(.system(size: 13, weight: .bold, design: .rounded))
                                .foregroundStyle(mintCyan)
                            Text("(\(credit.roleCn))")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(NIOThemePaint.text.opacity(0.6))
                        }
                        Text(credit.author)
                            .font(.system(size: 11, weight: .semibold, design: .rounded))
                            .foregroundStyle(sakuraPink)
                    }

                    Spacer()

                    Image(systemName: isExpanded ? "chevron.up.circle.fill" : "chevron.down.circle")
                        .font(.system(size: 13))
                        .foregroundStyle(lavenderDream)
                }
            }
            .buttonStyle(.plain)

            Text(credit.tagline)
                .font(.system(size: 11))
                .foregroundStyle(NIOThemePaint.text.opacity(0.75))
                .lineSpacing(2)

            if isExpanded {
                VStack(alignment: .leading, spacing: 4) {
                    Text(credit.allusionLabel)
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(pastelYellow)
                    Text(credit.allusion)
                        .font(.system(size: 10, design: .serif))
                        .foregroundStyle(NIOThemePaint.text.opacity(0.6))
                        .italic()
                }
                .padding(8)
                .background(NIOThemePaint.well)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(NIOThemePaint.stroke, lineWidth: 0.8))
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(10)
        .background(NIOThemePaint.fill)
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    // MARK: - 5. 神器核心机能矩阵

    private var featuresCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("✨ 核心全景机能套件")
                .font(.system(size: 15, weight: .bold, design: .rounded))
                .foregroundStyle(NIOThemePaint.text)

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                featureBadge(icon: "🏝️", title: "灵动岛 & 实时活动", subtitle: "锁屏与灵动岛实时监控")
                featureBadge(icon: "🔭", title: "观星行程看板", subtitle: "多源天文天气/辐射点/月相")
                featureBadge(icon: "🧬", title: "跨设备连通自愈", subtitle: "签名算法自动回退记住正确配置")
                featureBadge(icon: "⚡️", title: "全维电池 & 12V电瓶", subtitle: "功率/达成率/电瓶诊断")
                featureBadge(icon: "🚪", title: "雪豹海獭车门锁闭", subtitle: "7 门全景动态结界")
                featureBadge(icon: "🛞", title: "4 轮萌爪胎压监测", subtitle: "实时胎压与胎温网格")
                featureBadge(icon: "🧠", title: "智能识别与备份", subtitle: "分类路由/勾选导出/一键恢复")
                featureBadge(icon: "📑", title: "换电足迹财务大屏", subtitle: "累计花费与站点排行榜")
                featureBadge(icon: "📍", title: "高精度寻车导航", subtitle: "WGS-84/苹果/高德导航")
                featureBadge(icon: "🔐", title: "Widget 动态签名", subtitle: "动态 MD5 签名长期不失效")
            }
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 16)
                .fill(NIOThemePaint.fill)
                .overlay(
                    RoundedRectangle(cornerRadius: 16)
                        .stroke(NIOThemePaint.stroke, lineWidth: 1)
                )
        )
    }

    private func featureBadge(icon: String, title: String, subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(icon)
                .font(.system(size: 18))
            Text(title)
                .font(.system(size: 11, weight: .bold, design: .rounded))
                .foregroundStyle(NIOThemePaint.text)
            Text(subtitle)
                .font(.system(size: 9))
                .foregroundStyle(NIOThemePaint.text.opacity(0.55))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .background(NIOThemePaint.fill)
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    // MARK: - 6. 运行环境与设备信息

    private var deviceInfoCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("📱 设备与环境")
                .font(.system(size: 13, weight: .bold, design: .rounded))
                .foregroundStyle(NIOThemePaint.text)

            HStack {
                Text("软件版本")
                    .foregroundStyle(NIOThemePaint.text.opacity(0.6))
                Spacer()
                Text("v\(appVersion) (\(appBuild))")
                    .foregroundStyle(mintCyan)
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
            }
            .font(.system(size: 11))

            Divider().background(NIOThemePaint.stroke)

            HStack {
                Text("系统平台")
                    .foregroundStyle(NIOThemePaint.text.opacity(0.6))
                Spacer()
                Text("\(UIDevice.current.systemName) \(UIDevice.current.systemVersion)")
                    .foregroundStyle(NIOThemePaint.text)
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
            }
            .font(.system(size: 11))

            Divider().background(NIOThemePaint.stroke)

            HStack {
                Text("设备型号")
                    .foregroundStyle(NIOThemePaint.text.opacity(0.6))
                Spacer()
                Text(UIDevice.current.model)
                    .foregroundStyle(NIOThemePaint.text)
                    .font(.system(size: 11, weight: .medium))
            }
            .font(.system(size: 11))

            Divider().background(NIOThemePaint.stroke)

            HStack {
                Text("引擎架构")
                    .foregroundStyle(NIOThemePaint.text.opacity(0.6))
                Spacer()
                Text("SwiftUI 5.0 + ActivityKit")
                    .foregroundStyle(lavenderDream)
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
            }
            .font(.system(size: 11))
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 16)
                .fill(NIOThemePaint.fill)
                .overlay(
                    RoundedRectangle(cornerRadius: 16)
                        .stroke(NIOThemePaint.stroke, lineWidth: 1)
                )
        )
    }

    // MARK: - 底部署名

    private var footerSign: some View {
        VStack(spacing: 4) {
            Text("YumikoToys © 2026")
                .font(.system(size: 10, weight: .semibold, design: .rounded))
                .foregroundStyle(NIOThemePaint.text.opacity(0.4))
            Text("Crafted with 💖 and NIO Passion for Owners")
                .font(.system(size: 9))
                .foregroundStyle(NIOThemePaint.text.opacity(0.3))
        }
        .padding(.top, 6)
    }

    // MARK: - 梦幻背景

    private var animeBackground: some View {
        ZStack {
            themeService.backgroundPrimary()

            RadialGradient(
                colors: [sakuraPink.opacity(0.22), Color.clear],
                center: .topLeading,
                startRadius: 30,
                endRadius: 280
            )

            RadialGradient(
                colors: [lavenderDream.opacity(0.2), Color.clear],
                center: .bottomTrailing,
                startRadius: 50,
                endRadius: 320
            )
        }
    }
}

// MARK: - 关于页数据源（版本日志与功勋名录，关于页 / 更新日志页 / 分享长图三处共用）

struct NIOAboutRelease {
    let version: String
    let date: String
    let isLatest: Bool
    let items: [(category: String, points: [String])]
}

enum NIOAboutReleases {
    static let all: [NIOAboutRelease] = [
        // v5.15.0 (Build 2830)
        NIOAboutRelease(
            version: "v5.15.0 (Build 2830)",
            date: "2026-12",
            isLatest: true,
            items: [
                ("🚗 蔚来官方 App 功能移植（6.10.5 逆向）", [
                    "📰 社区推荐帖流：还原官方 App 社区首页推荐（square/feed 网关梯队 + 卡片列表），打开即拉取最新帖子，不走代理直连",
                    "📊 AI 月报：旅程月度总结（每日里程柱状图 + AI 文案点评），数据本地计算离线可用",
                    "🏆 行程成就体系：官方里程碑接口（journey/milestone）+ 本地徽章兜底（首航/千里/万里同行）",
                    "🎛 车控指令集扩充：从官方 rvs_* 目录新增宠物模式、露营模式、除霜、车载冰箱、换电操作等 18 项指令",
                    "📡 车控会话与社区请求强制绕过系统代理，国内直连"
                ]),
                ("🔭 观星更新体验", [
                    "🔄 手动检查更新：观星页新增刷新按钮，检查中转圈禁用，结果横幅反馈",
                    "📊 数据版本信息条：显示当前数据版本、生成时间与最近检查时间",
                    "🗄 过期行程优雅归档：已结束行程收进「已归档行程」折叠区，主列表只留进行中/未开始",
                    "🎨 修复观星行程灵动岛主题色不随主题更新：全组件按主题令牌取色，切换主题即时推送"
                ]),
                ("🛠 修复与改进", [
                    "✅ 修复自动签到没有生效：补上真正的签到动作链路（9:00 窗口 + 当日去重 + 重试冷却），接入启动/回前台/手动刷新",
                    "📂 修复共享目录不显示：启动即创建数据目录，首装后「文件」App / Finder 即可访问 NIO_Data",
                    "🕰 新增 OOTD 时光机彩蛋：连点 App 图标 3 次进入历史版本回顾（复古滤镜 + 卷号翻页）"
                ])
            ]),
        // v5.14.0 (Build 2829)
        NIOAboutRelease(
            version: "v5.14.0 (Build 2829)",
            date: "2026-11",
            isLatest: false,
            items: [
                ("⚡️ 端上能耗模型接管主卡", [
                    "🎯 移除旧版达成率评分：全面转向端上微型模型，主卡直接呈现个性化推测百公里电耗与置信度",
                    "🚀 即时启动零等待：引入电池容量与环境温差先验，首日零样本起即时输出动态预测，随日常用车无缝增量学习",
                    "📊 采集进度常驻：清晰显示当前行驶样本累积进度（0~8 段及以上），学习阶段一目了然",
                    "🖥 DEBUG 联合训练：App 导出权重 + 样本库，Mac 上 RidgeCV 离线重训择优，产物可回灌端上生效"
                ]),
                ("🔭 观星数据源自动更新", [
                    "🌐 数据源外链：每日自动拉取云端观星行程数据，HEAD + ETag 检测更新，前台每小时轮询，离线静默保留缓存",
                    "🧠 端上先验模型：从拉取的 JSON 学习「流星雨名/星座 → ZHR」「地名/城市/标签 → Bortle」，kNN 式模糊匹配，名字写法不同也能自动补全",
                    "📋 缺失字段补全卡改为折叠式摘要（缺失项胶囊 + 展开），不再平铺在详情页",
                    "🌌 导入全维自动推算：JSON 导入时自动计算月相照度/月出月落/月光干扰等级、天文晨昏真正黑夜窗口与辐射点地平轨迹",
                    "🗺 Bortle 规则库扩充：覆盖全国主流暗夜保护区与高山/海岛观星圣地"
                ]),
                ("🎨 界面与体验", [
                    "✨ 版本更新引导页（OOTD）焕新：特性卡片逐条淡入上浮、版本号高亮胶囊徽章、图标入场动画",
                    "🖼 修复小尺寸与 CarPlay 小组件背景叠加错影：仅在系统移除容器背景（CarPlay/待机）时才补画内嵌壁纸",
                    "📂 开启文件共享：NIO_Data 目录可在「文件」App / Finder 直接访问",
                    "🏝 灵动岛与锁屏卡片倒计时边界保护，彻底杜绝区间反转引发的潜在闪退",
                    "⚡️ 修复冷启动历史行程缓存加载竞争，确保模型就绪速度"
                ]),
                ("📦 备份与恢复", [
                    "🗃 数据文件随包备份：能耗模型样本/权重、观星先验库、行程与快照缓存按范围打包，重装不再丢失",
                    "📊 导出前实时摘要：显示本次将打包的各范围配置项数与数据文件数"
                ])
            ]),
        // v5.13.0 (Build 2828)
        NIOAboutRelease(
            version: "v5.13.0 (Build 2828)",
            date: "2026-11",
            isLatest: false,
            items: [
                ("⚡️ 端上能耗模型", [
                    "🎯 主卡切换端上微型模型：个性化推测百公里电耗 + 置信度展示",
                    "🚀 电池容量与环境温差先验冷启动，零样本即时输出动态预测"
                ]),
                ("🔭 观星行程智能补齐", [
                    "🌌 导入全维自动推算：月相照度/月出月落/天文晨昏与辐射点地平轨迹自动计算",
                    "🗺 Bortle 规则库扩充：全国主流暗夜保护区与高山/海岛观星圣地"
                ]),
                ("🛠 体验与稳定性修复", [
                    "🏝 灵动岛与锁屏卡片倒计时边界保护",
                    "⚡️ 修复冷启动历史行程缓存加载竞争"
                ])
            ]),
        // v5.13.0 (Build 2827)
        NIOAboutRelease(
            version: "v5.13.0 (Build 2827)",
            date: "2026-11",
            isLatest: false,
            items: [
                ("🔬 端上微型能耗模型", [
                    "⚡️ 智能个性化推测：引入 Accelerate 闭式解岭回归轻量模型，结合 11 维行车与环境特征（均速、急加减速频次、段内外温差、起始 SOC、时间窗口等）动态推算百公里电耗",
                    "📈 增量训练与平滑过渡：冷启动阶段展示模型预热进度条（8 段就绪），样本充足后自动切换为模型高精度预测并标明置信度",
                    "💾 本地安全环形沉淀：样本与模型权重全闭环存储于端上（≤300 条），零隐私外泄"
                ])
            ]),
        // v5.13.0 (Build 2826)
        NIOAboutRelease(
            version: "v5.13.0 (Build 2826)",
            date: "2026-11",
            isLatest: false,
            items: [
                ("🔭 观星行程", [
                    "🪄 智能字段补全：月光（本地月相计算）/ Bortle（观测点规则库）/ 常见流星雨 ZHR（IMO 静态表）进详情页自动回填，无需手动确认",
                    "📐 辐射点罗盘错位修复：当前位置标注移出罗盘绘区，不再与圆心读数重叠",
                    "📏 时间轴时间列加宽防换行，底部时刻不再挤压布局"
                ])
            ]),
        // v5.12.0
        NIOAboutRelease(
            version: "v5.12.0 (Build 2824)",
            date: "2026-11",
            isLatest: false,
            items: [
                ("🔗 跨设备连通性自愈", [
                    "🧬 签名算法自动回退：恢复备份到新设备后，若签名算法与 Token 配对不符被拒（401/403），自动用备选算法重试并记住正确配置，无需手动改设置",
                    "📡 网络权限诊断：连通失败命中「无线数据」受限（-1009）时给出明确提示，一键前往系统设置放开",
                    "🪄 联网弹窗触发：网络受限时补发轻量探测请求，触发系统「允许使用无线数据」授权弹窗；冷启动后台预热，辅助解锁侧载 App 被置灰的蜂窝开关"
                ]),
                ("✨ 界面修复", [
                    "🖼 版本更新引导页图标真正读取 App 图标资源（此前显示 SF Symbol 兜底箭头）",
                    "📝 关于页更新日志副标题自动汇总最新版本亮点，发新版无需手动维护",
                    "🧩 核心机能矩阵焕新：新增观星行程看板 / 跨设备连通自愈 / 智能识别与备份三项能力展示"
                ]),
                ("⚡️ 能耗评分", [
                    "📊 推测电耗采集进度条：能耗卡显示采集中 N/10 段，采满提示「样本充足 · 数据已就绪」",
                    "🫥 修复有行驶段但缺评分基准时实测行整行隐藏，现在也展示采集中进度"
                ])
            ]),
        // v5.11.0
        NIOAboutRelease(
            version: "v5.11.0 (Build 2821)",
            date: "2026-11",
            isLatest: false,
            items: [
                ("📦 分类备份与智能路由", [
                    "🗃 备份范围勾选导出：车辆凭证 / 观星行程 / 基础偏好可单独导出或勾选合集，文件名带范围标记",
                    "🧠 智能识别先分类再路由：备份合集 / 观星行程 JSON / 车辆凭证自动判别，贴错位置不再混乱",
                    "🛡 恢复修复：观星存档 Data 类型经备份 JSON（base64）往返不再丢失；观星恢复走专用合并通道",
                    "📋 备份页文件选择器不再置灰（重装/迁移文件 UTI 缺失场景）"
                ]),
                ("🔭 观星与备份提取", [
                    "📤 备份 JSON 可在观星页直接提取行程与解析规则；智能识别卡粘贴备份整包一键恢复",
                    "🐦 观鸟行程支持：物种清单（保护等级）与潮汐预估卡片",
                    "🧩 Schema 2.2 兼容：天体坐标自动镜像星图，observation/objects/near_objects 并入观测建议"
                ]),
                ("✨ 界面", [
                    "🎉 版本更新引导页图标换为 App 图标，欢迎语更名「欢迎来到蔚来看板」"
                ])
            ]),
        // v5.10.0
        NIOAboutRelease(
            version: "v5.10.0 (Build 2820)",
            date: "2026-11",
            isLatest: false,
            items: [
                ("🧠 智能导入强化", [
                    "🧩 Schema 2.2 兼容：coordinates.target 天体位置自动镜像为星图数据，行星冲日 / 超级月亮也有方位指示",
                    "🛠 观测指南入档：observation（装备/方位/定位）、objects（星等）、near_objects（邻近天体）自动并入观测建议",
                    "🐦 观鸟行程支持：物种清单（含保护等级）与潮汐预估卡片展示",
                    "🧾 缺失字段补全控件：窗口/ZHR/月相/辐射点/Bortle 可视化补全，保存为解析规则下次自动应用",
                    "♻️ 重复导入升级为更新合并：新 JSON 缺失字段保留旧档已补全内容，横幅区分新增/更新"
                ]),
                ("🔧 体验修复", [
                    "📤 分享导入成功后自动跳转观星界面并显示结果",
                    "🗂 重装或迁移后 JSON 文件在导入选择器中被置灰的问题（改为 public.data 兜底）",
                    "📐 观测环境网格卡片等高对齐，长文本不再挤压错位",
                    "🧭 辐射点罗盘圆心新增高度角/方位/状态读数，空白内容卡自动隐藏"
                ])
            ]),
        // v5.9.0
        NIOAboutRelease(
            version: "v5.9.0 (Build 2819)",
            date: "2026-11",
            isLatest: false,
            items: [
                ("🔭 观星行程增强", [
                    "📥 智能导入解析：自动识别单行程 / 行程数组 / 年历包裹（events）三种 JSON 形态，一次导入多个天象事件（超级月亮、行星冲日、流星雨）",
                    "🌙 月相字段别名归一：illumination_pct / moonrise_local 等新 schema 字段自动映射，纯文本日期窗口（「全夜」「黎明前」）智能推断起止时间",
                    "⛔ 跳过事件不再静默：reason_skip 自动展示为提示；评分说明（observation_score_note）卡片内显示",
                    "🌗 月相卡新增月出时间显示（超级月亮东升即看）"
                ]),
                ("🔄 实时数据与分享", [
                    "🆕 手动更新按钮：一键强制刷新 Open-Meteo / 7Timer / 日月 / AQI 全部数据源，绕过缓存并显示更新时间",
                    "📨 系统分享导入：在文件 App / 微信中分享 .json 观星计划文件到本 App 即自动解析入库",
                    "✅ 日历按钮状态持久化：写入系统日历后按钮变「已添加日历」，重启不丢失",
                    "🎨 实时活动主题换装：灵动岛 / 锁屏卡片配色跟随 App 全局主题，切主题即时热更新",
                    "🖌 主题切换即时生效：观星页背景与卡片随全局主题平滑过渡，无需重启"
                ])
            ]),
        // v5.8.0
        NIOAboutRelease(
            version: "v5.8.0 (Build 2816)",
            date: "2026-11",
            isLatest: false,
            items: [
                ("🔭 观星行程与暗夜追星", [
                    "🗺 观测计划 JSON 导入：支持解析专业天文观测计划（IMO/AMS 规范），包含极大期窗口、ZHR 流量、辐射点轨迹、月相光害与推荐观测点",
                    "🌤 实时视宁度与天气评估：观测窗口逐小时大气云量、透明度、视宁度角秒综合评分与预警",
                    "📅 系统日历同步：一键将观测窗口及多级提前提醒添加到系统日历",
                    "📱 灵动岛 / 实时活动：支持观星行程锁屏实时活动，抬腕即可追踪倒计时与天况"
                ])
            ]
        ),
        // v5.7.0
        NIOAboutRelease(
            version: "v5.7.0 (Build 2815)",
            date: "2026-11",
            isLatest: false,
            items: [
                ("⌚️ Apple Watch 腕上速览", [
                    "📱 全新独立 watchOS App：SOC 极光环 + 续航 + 充电倒计时 + 胎压四宫格 + 车内外温度，抬腕即览",
                    "🔗 WatchConnectivity 桥接：iPhone 刷新车况后自动推送最新快照到手表，手表端零凭证零请求",
                    "🎨 手表主题色跟随 iPhone 当前主题（十套预设同色值）"
                ]),
                ("🔬 实测电耗", [
                    "⚡️ 能耗评分卡新增「近期实测」：利用历史快照切分纯行驶段（≥20km、剔除中途充电与驻车耗电），SOC 差 × 电池容量 ÷ 里程测算真实电耗",
                    "📈 近 10 段按里程加权平均，无有效段时自动隐藏；后台预计算零 UI 开销"
                ]),
                ("⚡️ 自适应轮询快车道", [
                    "🚗 行驶中 / 充电中轮询自动提到 1 分钟（动态签名无过期，充电功率观感大幅提升），驻车维持设定间隔",
                    "🛣 车道切换写入诊断日志，可在抓包日志页查看"
                ]),
                ("🎨 主题华丽化", [
                    "🌈 十套主题渐变 / 强调 / 辉光全部提饱和、拉开色相层次",
                    "✨ 卡片新增极光三色标题条 + 顶部虹彩光晕 + 主题辉光投影，全局生效"
                ]),
                ("📖 版本更新引导页（OOTD）", [
                    "🌟 首次安装弹出欢迎引导；每个版本更新后首次启动弹出「本版新特性」，每个版本只弹一次",
                    "🎨 全屏主题色 + 极光光晕 + 特性卡片，自动读取更新日志无需维护文案"
                ]),
                ("🛠 修复与改进", [
                    "❄️ 修复设备重启后首次冷启动闪现「开始配置」空页的问题（cfprefsd 域未就绪时延迟复核凭证）",
                    "📱 Watch App 嵌入 iOS 包（Watch App 内一键安装）+ 补充手表图标与伴身声明",
                    "🏁 BGTask 任务标识 nonisolated 修复，消除 Swift 6 actor 隔离警告"
                ]),
                ("📄 开源协议", [
                    "📜 仓库新增 MIT LICENSE 文件，README 许可链接不再 404"
                ])
            ]
        ),
        // v5.6.0
        NIOAboutRelease(
            version: "v5.6.0 (Build 2814)",
            date: "2026-11",
            isLatest: false,
            items: [
                ("🚗 行程数据卡", [
                    "🗺 nio-dash 行程数据移植到 iOS：最近行程起终点、用时 / 里程 / 均速，急加速 / 急减速 / 急转弯仅发生时显示",
                    "📊 今日行驶 / 累计里程 / 激活天数三格速览，接口缺数时用本地 GPS 采样差值兜底"
                ]),
                ("🔋 充电锁定上限", [
                    "🎯 对齐 nio-dash 语义：限充直接读 lock_soc 展示（用户设定值优先），修复能量卡 / 车辆示意图 / CarPlay 限充空白"
                ]),
                ("📱 锁屏实时活动重构", [
                    "⚠️ 车门 / 车窗未关与胎压告警改为底部警示胶囊，未上锁时不再挤压内容出卡片",
                    "🔇 有告警时自动让位温度与刷新标签，卡片高度保持稳定"
                ]),
                ("🚗 CarPlay 小组件", [
                    "🖼 CarPlay / 待机会移除小组件背景，自定义壁纸改画进内容层兜底，车机上也能看到背景"
                ]),
                ("⌘ 快捷指令", [
                    "🗣 新增 Siri / Shortcuts：「刷新车况」后台拉取并播报结果，「车况速览」免联网播报电量续航与锁车状态"
                ])
            ]
        ),
        // v5.5.0
        NIOAboutRelease(
            version: "v5.5.0 (Build 2813)",
            date: "2026-11",
            isLatest: false,
            items: [
                ("🚗 可调节车辆仪表盘", [
                    "🗺 nio-dash Web 版俯视车况示意图移植到 iOS 主界面：车头朝左俯视图，轮胎 / 四门 / 前备箱 / 尾门 / 充电口 / 座舱 / 灯光全部可交互",
                    "👆 轻点任意部件弹出实时状态卡：胎压胎温、车门车窗开度、充电功率与限充、车锁空调温度、灯光状态",
                    "🔌 家充桩仅在充电时出现：桩体 + 呼吸 LED + 充电线与充电口联动脉动，轻点查看充电摘要",
                    "📐 示意图按内容边界自适应缩放，iPhone / iPad 双端撑满 Hero 区域；修复部件点击热区错位",
                    "🧩 Hero 二选一布局：示意图模式 = 左信息列 + 右车视图（Web 版同款，无叠加）；渐变模式 = 原版渐变信息卡，设置页随时切换"
                ]),
                ("🗑 移除", [
                    "🖼 下线主页车型图片（内置车图 Vision 抠图 / 相册导入），旧设置自动迁移到俯视示意图"
                ])
            ]
        ),
        // v5.4.0
        NIOAboutRelease(
            version: "v5.4.0 (Build 2812)",
            date: "2026-11",
            isLatest: false,
            items: [
                ("🧮 心理学引擎 v5.1-v5.2", [
                    "🛡 Theil–Sen 稳健趋势斜率 + Mann–Kendall 显著性检验：趋势解读区分真实信号与随机噪声",
                    "🎯 首测先验收缩：首轮聚合起点向中性先验收缩，防止单轮极端印象锚定长期轨迹",
                    "📊 综合分新增「± 轮间波动」误差条：测量误差可视化，读数不稳时差异解读应保守",
                    "🕐 默契时窗提示：双方评分相隔超过 14 天时自动提示情境效度",
                    "⚡ 密码派生密钥会话缓存 + 后台拉伸：输入密码与评分全流程不再卡顿",
                    "📐 看板依据文案与理论页全部同步新算法"
                ]),
                ("🖥 主界面化", [
                    "🚪 实验室从弹窗改为主界面页面：从设置页 / 关于页直接推入导航栈，支持系统返回手势",
                    "📚 新增心理学理论依据页：七章节原生文档（六维模型 / 计算流水线 / 隐私加密 / 伦理声明 / 14 篇参考文献），与看板「依据」同源联动"
                ]),
                ("🔁 判定防抖", [
                    "✨ 心动火花等级滞后缓冲（±1.5 分边界沿用上期），评级 / 类型 / 火花三重防抖一致化",
                    "📈 旧结果打开即按新算法自动重算迁移，历史数据无缝升级"
                ]),
                ("💬 Aron 36 问练习", [
                    "🃏 心理学经典「36 个爱上一个人的问题」完整移植：三组渐进式自我表露 × 12 问，双人翻卡仪式感（组徽章 / 全局进度 / 方向感知翻页动画）",
                    "👀 原始协议收尾四分钟对视倒计时彩蛋，完成庆祝卡与回到题目入口",
                    "📖 五段式专业依据：原始实验数据 + 社会渗透理论（Altman & Taylor, 1973）+ 表露互惠规范 + 对视研究出处（Kellerman et al., 1989）+ 分组使用建议，练习页与理论页同源展示",
                    "🎯 畅聊感处于待培育区时自动出现在看板，全程零数据记录"
                ]),
                ("✨ 实验室 v5.2 体验增强", [
                    "🔖 Aron 36 问进度记忆：练习可分次完成，重开自动接续上次题号，完成对视后清零",
                    "📎 评分情境标签：美食探店 / 异地视频 / 旅行出游等快捷标签随原始分加密存档，附上轮标签对照，纵向比较排除情境干扰",
                    "👆 轮次回溯：轻点趋势曲线数据点回看当轮匿名摘要（时间 + 聚合分 + 章节号，不含留言与原始分）",
                    "🎉 纪念里程碑：连载每满 10 章 / 双方各评满 10 轮弹出庆祝卡，仪式感拉满",
                    "🧮 看板新增「心理学引擎 · v5.2」版本徽章与一句话说明，理论页同步升级至八步流水线"
                ]),
                ("🩹 修复", [
                    "🐛 实验室弹窗「关闭」按钮文本偶尔随布局漂移的抖动"
                ])
            ]
        ),
        // v5.3.0
        NIOAboutRelease(
            version: "v5.3.0 (Build 2811)",
            date: "2026-11",
            isLatest: false,
            items: [
                ("💞 恋爱好感度实验室", [
                    "🐰 关于页点击兔子头像进入：蜜柑 🍊 × 夏老师 🫧 双人密码盲评互评游戏",
                    "🔦 双阶段心理学体系：初识心动期（Aron 亲近感实验 / Byrne 相似-吸引）/ 深度关系期（Sternberg 三角 + Gottman + 依恋理论），看板可切换",
                    "🙈 军事级加密：AES-256-GCM 密封原始评分与留言，密钥由本人密码 2 万轮拉伸派生，对方只见聚合结论不见原始分"
                ]),
                ("🧠 循证心理学引擎", [
                    "📐 看板每项数据均附「依据」展开：完整计算式 + 文献出处（14 篇实证研究）",
                    "📈 指数移动平均（EMA α=0.6）纵向平滑多轮评分，留言情绪由 NaturalLanguage 端内模型实时演算（±6 分加成）",
                    "⚖️ 新增六维均衡度与结果稳定度分级：轮次越多结论越可信",
                    "✨ 判定体系：心动火花等级（初识期）/ Sternberg 八种爱情类型（稳定期）+ 默契指数 + 相性评级 SSS-C"
                ]),
                ("🎮 玩法与体验", [
                    "📖 三页分步引导轮播：欢迎 → 玩法规则 → 隐私与理论",
                    "🔁 无限次重写评分即连载新章节，本人可见「上次评分」对照与轮间变化量",
                    "📤 分享结论卡：结论渲染为高清分享图，严格不含任何个人原始分",
                    "🛡 独立重置向导：任一方密码授权，或忘记密码恢复路径（确认短语 + 冷静期）",
                    "📍 触发彩蛋后设置页出现常驻入口"
                ])
            ]
        ),
        // v5.2.1
        NIOAboutRelease(
            version: "v5.2.1 (Build 2810)",
            date: "2026-11",
            isLatest: false,
            items: [
                ("🖼 自定义背景全面升级", [
                    "📐 小 / 中 / 锁屏三个展示位独立裁剪与存储，只设一个尺寸其余自动补图",
                    "🧠 Vision 智能选区：自动识别画面主体并框进取景口",
                    "🎯 焦点填充：取景随实际容器尺寸自适应，任何比例下与裁剪所见一致",
                    "✂️ 裁剪编辑器：拖动 / 双指缩放 / 手动旋转 90°，修复 Live Photo 方向颠倒"
                ]),
                ("🎨 遮罩上帝模式", [
                    "🎚️ 遮罩风格（跟随主题 / 压暗 / 提亮）+ 起止浓度滑条自由调节",
                    "🔤 文字色调随遮罩明暗自动翻转，深浅遮罩下都清晰可读",
                    "💾 三个背景保存方案：整套配置一键存取切换"
                ]),
                ("🏝 灵动岛与锁屏", [
                    "👆 点击灵动岛 / 锁屏卡片深链进 App：立即刷新车况 + 主卡片弹性入场动画",
                    "🩹 修复扩展进程内存峰值导致的背景加载失败"
                ]),
                ("🌸 全局主题动效", [
                    "✨ 统一动效曲线与控件按压手感，主题切换弹簧过渡",
                    "🎭 文字色调跟随遮罩模式自适应（压暗浅字 / 提亮深字）"
                ]),
                ("🔬 诊断与抓包", [
                    "🧬 诊断页新增「原始数据块查看器」：RVS status 全块语义分组 + 键值复制",
                    "🚀 小火箭模块 v3.3：快捷场景请求捕获；RVS 自动追加 field=exterior 重签",
                    "➖ 看板移除暂无法显示的车速行"
                ]),
                ("🏅 功勋名录", [
                    "🌊 新增：夏无隅（电波缪斯·杏坛信使）"
                ])
            ]
        ),
        // v5.2.0
        NIOAboutRelease(
            version: "v5.2.0 (Build 2809)",
            date: "2026-11",
            isLatest: false,
            items: [
                ("📥 凭证收件箱", [
                    "📦 Shadowrocket 直推的每一个字段（车级/用户级 Token、VehicleID、设备指纹…）集中展示",
                    "👁️ Token 默认打码显示，点击「显示明文」再查看，旁人窥屏不尴尬",
                    "📋 点任意行一键复制单项，或「复制全部 JSON」整包带走",
                    "📤⬇️ 支持导出整包 JSON 存到「文件」App，也可从文件导入回填（换机迁移凭证）",
                    "🎯 官方车控样本 / 🔬 扫码授权链路样本独立分区，展开查看原文 + 一键复制",
                    "💾 收件箱持久化：重启 App 内容不丢，右上角一键清空"
                ]),
                ("🚀 Shadowrocket 模块 v3.1", [
                    "🎟️ 新增用户级 Token 捕获（主 App 会话，车控/蓝牙钥匙/RVS 必需）",
                    "🎯 官方 App 点车控按钮自动捕获指令原文（端点 + body），App 诊断页可查",
                    "🔬 新增车机扫码授权链路（poseidon）响应捕获：工程模式扫码的服务端权限判定原文直接抓给你看",
                    "📡 捕获到车控/扫码样本时系统通知即时提醒"
                ]),
                ("🧹 智能识别净化", [
                    "✂️ 剪贴板智能识别自动过滤抓包样本字段：车控/扫码样本里的 URL 与 Token 不再误填进凭证",
                    "🏷️ 过滤动作在解析备注中明示，填入内容干净可审计"
                ]),
                ("🌸 横幅改进", [
                    "🩹 修复凭证回填从不弹应用内横幅的问题（此前走静默刷新路径）",
                    "🏠 设置页停留时也能看到横幅（此前只有主页能看到）",
                    "👆 横幅点击任意位置提前关闭，停留时长 2.8s → 3.5s，文案支持两行不截断"
                ]),
                ("🔐 安全加固", [
                    "🗝️ 签名密钥移出代码仓库：本地以 gitignore 的私有文件分发，公开仓库不再含真实密钥",
                    "🧾 手动更新安装不受影响；新环境需在设置页填入签名密钥"
                ]),
                ("🛠 车控与状态修复", [
                    "⏱️ 修复剩余充电充满时间不准：优先采用服务端 estimate_charge_end_time",
                    "🔋 修复限充上限恒显 90%：剔除 max_soc 误兜底",
                    "🚙 修复行驶中车速不显示（speed 字符串解码兜底）",
                    "🗺️ 修复停车后地图不实时刷新（相机跟随坐标更新）",
                    "🏝️ 修复灵动岛充电布局错位 + 强制下岛后无法再次上岛（自愈机制）",
                    "⚠️ 充电中充电口盖打开不再误报「注意」",
                    "♨️ 新增强化干燥 / 极速除霜 / 座舱过热保护特殊模式显示（灵动岛 / Widget / 看板）",
                    "🔋 省电模式小组件：充电期预生成预测电量时间线，刷新延迟显著降低",
                    "🎛️ 车控面板扩至 16 项指令（座垫加热/电池预热/遮阳帘/V2L 放电等）+ WebSocket 实时指令流 + 蓝牙钥匙面板"
                ])
            ]
        ),

        // v5.1.7
        NIOAboutRelease(
            version: "v5.1.7 (Build 2808)",
            date: "2026-11",
            isLatest: false,
            items: [
                ("🔄 智能刷新策略", [
                    "🌙 进入后台立即刷新一轮车况：亮屏切走聊天 / 锁屏都即时同步",
                    "🌞 回到前台自动刷新（与上次拉取间隔 ≥ 1 分钟）",
                    "📰 刷新结果横幅：「数据已更新 / 无数据更新 / 拉取失败」，自动消失不打扰",
                    "⏱️ 只有数据真实变化才推进主界面更新时间（显著内容指纹比对，无变化不伪装成刚刚刷新）"
                ]),
                ("📱 Widget 与实时活动", [
                    "🏷️ 桌面小组件（小 / 中）与锁屏实时活动新增刷新结果标签「已更新 / 无数据更新」",
                    "💚 已更新为绿色高亮，无数据更新弱化显示，与主 App 判定同源"
                ]),
                ("🚗 同行智能监测", [
                    "📍 手机接近爱车且快速移动时自动进入高频同步（30 秒 / 次）",
                    "🚦 智能识别行驶中 / 等灯低速 / 到达目的地，状态变化横幅提示",
                    "🔒 到达目的地后自动确认落锁状态，未上锁立即警示提醒",
                    "🛡 位置仅本地比对车辆坐标，不存储、不上传"
                ])
            ]
        ),

        // v5.1.5
        NIOAboutRelease(
            version: "v5.1.5 (Build 2807)",
            date: "2026-10",
            isLatest: false,
            items: [
                ("🏠 桌面小组件", [
                    "🚗 「蔚来车况」小 / 中尺寸桌面 Widget：电量、续航、充电状态一目了然",
                    "⚡️ 充电功率 / 限充上限 / 车内外温度 / 特殊模式徽章（中尺寸）",
                    "🔄 主 App 每次刷新车况自动同步快照，主题色跟随 App 主题"
                ]),
                ("🏝 灵动岛开关胶囊", [
                    "🎛️ 控制中心 / 锁屏新增「灵动岛车况」控制胶囊（iOS 18+）",
                    "👆 被强制下岛后一键重新上岛，立即重建实时活动",
                    "🩹 修复失效引用导致的永久下岛：任何数据刷新自动自愈回岛"
                ]),
                ("🔋 充电显示修复", [
                    "✅ 修复充电状态可能不显示：充电功率兜底判定（数据缺 charge_state 也可识别）",
                    "🎯 修复充电上限显示错误：优先 target_soc_percentage（用户设定限充），不再误用满电 CLTC 字段"
                ]),
                ("🌙 后台刷新", [
                    "🌙 BGTaskScheduler 后台任务：退到后台仍定期拉取车况并刷新灵动岛",
                    "🔁 刷新链自动续期，车况与实时活动后台保持新鲜"
                ]),
                ("🚗 CarPlay 支持", [
                    "🖥️ 连接 CarPlay 自动显示车况列表：电量 / 续航 / 充电功率 / 车锁 / 温度 / 总里程",
                    "📋 一级详情页：限充、胎压、充电桩类型、12V 电瓶等全维状态",
                    "🔄 数据自动刷新 + 一键手动刷新"
                ]),
                ("🔔 Token 过期提醒", [
                    "🩹 修复 Token 失效（HTTP 401/403）完全静默：之前只写诊断日志，界面毫无提示",
                    "🚨 看板顶部新增红色警示横幅 + 错误触感，「凭证失效」红点同步点亮",
                    "👆 点击横幅直达配置页；重新配置拉取成功后自动复位，轮询恢复正常频率",
                    "🐢 修复 15 分钟降频退避永不生效的问题：Token 失效时不再疯狂重试撞接口"
                ]),
                ("⚡️ 性能优化", [
                    "🔋 桌面 Widget 仅在车况真实变化时刷新时间线，不再每轮轮询唤醒 Widget 进程白耗电",
                    "🏝 灵动岛系统活动查询合并降频，减少跨进程开销"
                ]),
                ("✨ 启动动画 v5.3 · 星流汇聚", [
                    "🌌 极光漂移背景：三团主题色柔光缓慢游移",
                    "💫 向心星流：40 颗光尘螺旋吸入充能环，越近越快；充能光头亮斑跑在进度环前端",
                    "💥 完成瞬间粒子爆发 + 三重冲击波扩散",
                    "🪪 Logo 3D 翻转入场 + 主标题「蔚来 · 兔可可」逐字上浮",
                    "🔌 全部粒子层 Canvas 单层绘制（30fps 上限），华丽但省电"
                ])
            ]
        ),

        // v5.1.0
        NIOAboutRelease(
            version: "v5.1.0 (Build 2701)",
            date: "2026-10",
            isLatest: false,
            items: [
                ("🪞 灵动岛适配（Duo / 全机型）", [
                    "🔋 紧凑区重构：左图标 + 右 SOC 数字，告别挖孔裁切（旧版「2 / 11…」）",
                    "⚡️ 充电闪电 / 低电橙 / 主题色电量图形，未锁车橙色警示点",
                    "📖 续航与充满倒计时保留在长按展开态"
                ]),
                ("📱 Duo 折叠屏与 iPad 全面适配", [
                    "🧭 特斯拉式侧边栏：8 大功能分类 + hero 车图常驻主区",
                    "🌗 折叠↔展开形态自适应：≥780pt 自动双列（看板与设置）",
                    "🖥️ 设置页大屏全屏呈现：个性化左列 / 连接配置右列",
                    "🎨 自定义折叠按钮与淡色标题条，替换系统玻璃钮",
                    "📐 侧栏图标统一宽度间距，multicolor 红车图标归入主题色"
                ]),
                ("🛠 修复与优化", [
                    "🧩 特殊模式识别修复：宠物 / 露营 / 不下电键名对齐真实 RVS 字段",
                    "🧊 智能外设卡语义化开关解析，不再显示原始遥测键名",
                    "📍 车辆位置卡文字叠印修复",
                    "🖼️ 主页车型标题跟随设置（特别版名称映射）+ Vision 抠图车图展台光",
                    "⌨️ 设置页首页名称输入框溢出修复",
                    "🔑 统一设备指纹（User-Guid / app_ver / UA），防服务器多端误判踢线",
                    "🛰 抓包脚本与 App 解析全链路同步新指纹字段"
                ])
            ]
        ),

        // v5.0.0
        NIOAboutRelease(
            version: "v5.0.0 (Build 2700)",
            date: "2026-10",
            isLatest: false,
            items: [
                ("🚀 启动动画系统 · 多风格可选", [
                    "⚡️ 能量充能（默认）：电池环 0→100% 充能 + 电弧凝聚高清 Logo",
                    "🕹️ 像素重制 v5：15x15 点阵波次点亮，复古像素美学",
                    "🐇 极简快启：Logo 淡入 + 细进度线，≤1.1s 直达看板",
                    "🎛️ 设置页新增启动动画卡片：风格 / 节奏（标准·疾速）/ 每日仅首次 / 触感开关 / 一键预览",
                    "🔋 省电动效模式下自动切换极简快启"
                ]),
                ("📊 看板六大增强卡（参考 ha-nio / NIO-Dash）", [
                    "🛡️ 特殊模式卡：守卫 / 宠物 / 露营 / 不下电保持 / V2L 对外放电",
                    "🧊 智能外设卡：12V 低压电瓶 · 车载冰箱 · 座舱加热 · 车灯照明",
                    "🏆 能耗评分卡：CLTC 续航达成率 S/A/B/C 评级 + 推算百公里电耗 + SOC 差值近期实测均值（纯行驶段加权）",
                    "📈 历史趋势卡：近 7 日 SOC 电量曲线 + 每日行驶里程柱状图（Swift Charts）",
                    "🔧 维保追踪卡：整车健康分 · 五项耗材寿命进度 · 累计保养花费",
                    "🗺️ 行驶轨迹卡：当日 GPS 采样路径地图回放"
                ]),
                ("⚙️ 平台与底层", [
                    "📱 最低系统要求提升至 iOS 26，全面拥抱现代 API",
                    "💾 服务订单本地持久化（orders.json），冷启动即刻可用",
                    "🏷️ 版本号升级至 5.0.0"
                ])
            ]
        ),

        // v4.8.0
        NIOAboutRelease(
            version: "v4.8.0 (Build 2700)",
            date: "2026-08",
            isLatest: false,
            items: [
                ("🎨 主题系统 v2 · 全新三系七主题", [
                    "🐰 二次元系：蜜桃兔兔（浅）、樱夜粉兔（深）、抹茶奶盖（浅）",
                    "◻️ 简洁系：云石膏（浅）、曜石灰（深），单色克制极简",
                    "⚡️ 酷系：赛博霓虹（深）、暮光星野（深）",
                    "🌗 全新浅色主题支持：看板 / 设置 / 关于 / 日志全页面墨字白卡自适应",
                    "🎨 灵动岛与锁屏实时活动同步跟随主题配色"
                ]),
                ("🏝️ 灵动岛与实时活动重做", [
                    "⚡️ 充电时展示实时功率与免刷新充满倒计时",
                    "🚨 车窗/车门未关好时锁屏卡片顶部告警条提示",
                    "🛞 胎压四轮同显并新增 12V 电瓶与冰箱 / V2L 放电状态",
                    "🎯 展开态重排：电量实估 / 续航双数字 + 模式状态 + 电量进度条"
                ]),
                ("🚀 性能优化", [
                    "📉 灵动岛数据无显著变化时跳过更新，降低系统功耗",
                    "🧵 轨迹历史 JSON 编码与持久化全部移出主线程",
                    "⏱️ 缓存全局 DateFormatter，消除高频刷新下的重复创建开销",
                    "🔋 新增省电动效开关，一键关闭流光与浮动等常驻动画"
                ])
            ]
        ),

        // v4.7.0
        NIOAboutRelease(
            version: "v4.7.0 (Build 2620)",
            date: "2026-08",
            isLatest: false,
            items: [
                ("🚀 NIO-Dash & ha-nio 全面功能大移植", [
                    "💻 车机系统与固件 FOTA 版本展示（零件号、上一版本与升级状态）",
                    "🔋 动力电池全维诊断（实时充电功率 kW、达成率、充电上限、锁电量、V2L 对外放电）",
                    "⚡️ 低压 12V 蓄电池监控（12V 小电瓶 SOC % 与实时电压监测）",
                    "🧊 车载智能冰箱（开关状态、当前与目标温度）与 PM2.5 空气质量健康",
                    "💡 车外灯光与照明系统监测（近光灯、远光灯、示宽灯、双闪警报）",
                    "📍 停车位置高精度纠偏寻车（WGS-84/GCJ-02、苹果地图/高德地图一键导航寻车）",
                    "♨️ 暖风座舱超强干燥（高温超强干燥模式、极速除霜、极速制冷制热、座舱过热保护）",
                    "📑 换电站足迹与财务大屏（累计换电次数、总花费、单次均价、Top 换电站打卡排行榜）"
                ]),
                ("🔐 动态 Widget 签名与稳定性", [
                    "⚡️ 新增 Widget 动态签名模式，每次拉取动态生成时间戳与 MD5 校验码，长期运行永不失效",
                    "🛠️ 彻底修复了 iOS 报文渲染引发的 EXC_BAD_ACCESS (code=2) 闪退问题",
                    "🪄 全新升级一键抓包嗅探插件，车况、换电、签到全量一次性一键截取导入"
                ]),
                ("🎨 视觉与体验全面进阶", [
                    "🌸 保留 2026款 ET5 自然奇境特别版，并开放全系 9 大车型与全车漆涂装自由选择",
                    "✨ 5 大动漫主题系统移植（深空霓虹、日系治愈、赛博二次元、软萌可爱、新海诚）",
                    "🏝️ 灵动岛与锁屏实时活动毫秒级同步联动",
                    "⏱️ 优化开屏像素绘制动画时序，更方便截屏分享与后台资源初始化"
                ])
            ]
        ),

        // v4.6.5
        NIOAboutRelease(
            version: "v4.6.5 (Build 2612)",
            date: "2026-08",
            isLatest: false,
            items: [
                ("⚡️ 蔚来核心数据看板", [
                    "⚡️ 萌动超能双色电量能量流光槽",
                    "🚪 雪豹与海獭可爱守护结界（7门车锁动态状态）",
                    "🛞 4 轮萌爪胎压与温度网格矩阵监测",
                    "📅 蔚来每日签到与连续连击天数统计",
                    "🏝️ 首次引入 Live Activity 灵动岛与锁屏实时车况监控"
                ])
            ]
        )
    ]

    static var latest: NIOAboutRelease {
        all.first { $0.isLatest } ?? all[0]
    }
}

/// 功勋名录单条记录
struct NIOAboutCredit {
    let roleKey: String
    let roleName: String
    let roleCn: String
    let author: String
    let tagline: String
    let allusionLabel: String
    let allusion: String
}

enum NIOAboutCredits {
    static let all: [NIOAboutCredit] = [
        NIOAboutCredit(
            roleKey: "artificer",
            roleName: "The Grand Artificer",
            roleCn: "伟大之工匠",
            author: "@🍊蜜柑工具人",
            tagline: "“以铁血铸就逻辑城邦，夜以继日斩尽千百 Bug，使车况高塔永不倒塌。”",
            allusionLabel: "📖 莎翁典籍溯源：",
            allusion: "《麦克白》第一幕第二场：‘Brave Macbeth — well he deserves that name!’（勇敢的麦克白——他当得起这个称号！）"
        ),
        NIOAboutCredit(
            roleKey: "undying_wave",
            roleName: "Muse of the Undying Wave",
            roleCn: "电波缪斯·杏坛信使",
            author: "@🫧夏无隅",
            tagline: "“素缎墨兰立于庭前，以粉笔为电键、诗书为长码；落笔成波，声声不逝——长河无声奔去，唯爱与信念永存。”",
            allusionLabel: "电波典籍溯源：",
            allusion: "舞剧《永不消逝的电波》剧铭：‘长河无声奔去，唯爱与信念永存。’；1958 电影版李侠绝笔电文：‘同志们，永别了，我想念你们。’其名‘无隅’亦出自《道德经》——‘大方无隅，大器晚成。’"
        ),
        NIOAboutCredit(
            roleKey: "limner",
            roleName: "The Limner of the Sigil",
            roleCn: "徽记描绘者",
            author: "@会拧头的ruarua怪",
            tagline: "“洗不净手中极彩墨迹，以神笔抹去世间平庸，赐予蔚来看板华美绝伦之霓裳。”",
            allusionLabel: "📖 莎翁典籍溯源：",
            allusion: "《麦克白》第五幕第一场：‘Out, damned spot!... All the perfumes of Arabia will not sweeten this little hand.’（洗掉，该死墨迹！阿拉伯所有香料都洗不净这只手。）"
        ),
        NIOAboutCredit(
            roleKey: "chronomancer",
            roleName: "The Chronomancer",
            roleCn: "星象守时者",
            author: "@🐰兔可可",
            tagline: "“恪守星辰之轨，使时间与车况分秒必争，灵动岛与锁屏活动永无毫厘差池。”",
            allusionLabel: "📖 莎翁典籍溯源：",
            allusion: "《麦克白》第二幕第一场：‘The moon is down; I have not heard the clock.’（月已下沉，我未闻钟响。）"
        ),
        NIOAboutCredit(
            roleKey: "cleanpark_leopard",
            roleName: "The Sovereign of Clean Park",
            roleCn: "净泊雪原领主",
            author: "@Clean Park里的雪豹",
            tagline: "“驾驭 2026款 ET5 自然奇境穿梭于 Clean Park 净界雪原，执掌超能电能与灵动车况，令千里征途风驰电掣、永不止息。”",
            allusionLabel: "📖 莎翁典籍溯源：",
            allusion: "《麦克白》第一幕第二场：‘Like valour\'s minion carved out his passage.’（宛如英勇之化身，斩开前进之路！）"
        )
    ]
}

// MARK: - 独立更新日志视图 (Release Notes)

// MARK: - 关于页分享长图（横版小册子：左栏品牌+最新版日志 / 右栏功勋名录）

/// 横版可分享长图：左栏为品牌头部与最新版本更新日志，右栏为功勋名录；
/// 名单与日志实时取自关于页共享数据源（NIOAboutReleases / NIOAboutCredits）
struct NIOAboutLongShareView: View {
    @ObservedObject private var themeService = AnimeThemeService.shared

    private var sakuraPink: Color { themeService.accentColor() }
    private var mintCyan: Color { themeService.glowColor() }
    private var lavenderDream: Color { Color(hex: themeService.currentToken.gradientEnd) }

    // 小册子固定配色（容器固定，内容区跟随当前主题保证可读）
    private let paper = Color(red: 0.996, green: 0.941, blue: 0.929)      // 暖粉纸底
    private let ink = Color(red: 0.23, green: 0.20, blue: 0.21)           // 墨色正文
    private let rose = Color(red: 0.906, green: 0.302, blue: 0.478)       // 玫红强调

    private let latest = NIOAboutReleases.latest

    /// 实时读取当前 App 图标（Bundle 主图标，渲染期动态取，无需静态资源）
    private var appIconImage: UIImage? {
        guard let icons = Bundle.main.infoDictionary?["CFBundleIcons"] as? [String: Any],
              let primary = icons["CFBundlePrimaryIcon"] as? [String: Any],
              let iconFiles = primary["CFBundleIconFiles"] as? [String],
              let iconName = iconFiles.last else { return nil }
        return UIImage(named: iconName)
    }

    var body: some View {
        VStack(spacing: 14) {
            // 顶部胶囊标题条（当前主题色标题实时读取）
            HStack(spacing: 6) {
                Text("✨").font(.system(size: 12))
                Text("\(themeService.currentStyle.displayName) · 关于本作 · 定制分享卡")
                    .font(.system(size: 12, weight: .heavy, design: .rounded))
                    .foregroundStyle(rose)
                Text("✨").font(.system(size: 12))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(Capsule().fill(Color.white))
            .overlay(Capsule().stroke(rose.opacity(0.22), lineWidth: 1))
            .shadow(color: rose.opacity(0.12), radius: 8, y: 3)

            HStack(alignment: .top, spacing: 14) {
                // ── 左栏：品牌头部 + 最新版本更新日志 ──
                VStack(spacing: 12) {
                    // 品牌 hero 白卡（参考关于页头部样式；图标实时读取 App 图标）
                    VStack(spacing: 8) {
                        if let icon = appIconImage {
                            Image(uiImage: icon)
                                .resizable()
                                .interpolation(.high)
                                .frame(width: 56, height: 56)
                                .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                                        .stroke(Color.white, lineWidth: 2)
                                )
                                .shadow(color: rose.opacity(0.25), radius: 10, y: 3)
                        } else {
                            Text("💞")
                                .font(.system(size: 44))
                                .shadow(color: rose.opacity(0.22), radius: 10)
                        }
                        Text("YumikoToysRR")
                            .font(.system(size: 26, weight: .heavy, design: .rounded))
                            .foregroundStyle(ink)
                        Text("蔚来萌动智能车况看板 & 灵动岛实时助理")
                            .font(.system(size: 11, weight: .semibold, design: .rounded))
                            .foregroundStyle(rose)
                        Text("v4.6.5 → \(NIOAboutReleases.latest.version.split(separator: " ").first.map(String.init) ?? "")")
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .foregroundStyle(ink.opacity(0.6))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 4)
                            .background(Capsule().fill(paper))
                            .overlay(Capsule().stroke(rose.opacity(0.2), lineWidth: 1))
                    }
                    .padding(.vertical, 18)
                    .frame(maxWidth: .infinity)
                    .background(bookCard)
                    .shadow(color: ink.opacity(0.07), radius: 10, y: 4)

                    // 最新版本更新日志（原麦克白彩蛋区位置）
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("📖 最新版本更新日志")
                                .font(.system(size: 13, weight: .heavy, design: .rounded))
                                .foregroundStyle(ink)
                            Spacer()
                            Text(latest.version)
                                .font(.system(size: 10, weight: .bold, design: .monospaced))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Capsule().fill(rose))
                        }

                        ForEach(latest.items, id: \.category) { item in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(item.category)
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundStyle(mintCyan)
                                ForEach(item.points, id: \.self) { pt in
                                    HStack(alignment: .top, spacing: 6) {
                                        Text("•")
                                            .font(.system(size: 10))
                                            .foregroundStyle(lavenderDream)
                                        Text(pt)
                                            .font(.system(size: 10))
                                            .foregroundStyle(ink.opacity(0.82))
                                            .lineSpacing(2)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                }
                            }
                            .padding(9)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                RoundedRectangle(cornerRadius: 9)
                                    .fill(paper.opacity(0.7))
                            )
                        }
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(bookCard)
                    .shadow(color: ink.opacity(0.07), radius: 10, y: 4)
                }
                .frame(width: 545)

                // ── 右栏：功勋名录（实时取自关于页数据源）──
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("🎭 Dramatis Personae")
                            .font(.system(size: 14, weight: .heavy, design: .rounded))
                            .foregroundStyle(ink)
                        Spacer()
                        Text("功勋名录")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(rose)
                    }
                    .padding(.bottom, 2)

                    ForEach(NIOAboutCredits.all, id: \.roleKey) { credit in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(credit.roleName)
                                .font(.system(size: 12, weight: .bold, design: .rounded))
                                .foregroundStyle(mintCyan)
                            Text("\(credit.roleCn) · \(credit.author)")
                                .font(.system(size: 10, weight: .bold, design: .rounded))
                                .foregroundStyle(rose)
                            Text(credit.tagline)
                                .font(.system(size: 9))
                                .foregroundStyle(ink.opacity(0.72))
                                .lineSpacing(2)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 10)
                                .fill(Color.white)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 10)
                                .stroke(ink.opacity(0.05), lineWidth: 1)
                        )
                    }

                    // 恋爱实验室入口暂时整体隐藏（含引擎卡），恢复时取消注释
                    /*
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Text("🧮 恋爱好感度实验室")
                                .font(.system(size: 12, weight: .heavy, design: .rounded))
                                .foregroundStyle(ink)
                            Spacer()
                            Text("心理学引擎 · \(NIODatingEngine.algorithmDisplayName)")
                                .font(.system(size: 9, weight: .bold, design: .monospaced))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Capsule().fill(rose))
                        }
                        Text(NIODatingEngine.algorithmDescription)
                            .font(.system(size: 9))
                            .foregroundStyle(ink.opacity(0.72))
                            .lineSpacing(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 10)
                            .fill(Color.white)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 10)
                            .stroke(ink.opacity(0.05), lineWidth: 1)
                    )
                     */
                }
                .frame(width: 400)
            }

            // 底部 footer 胶囊
            Text("Made with 💞 · YumikoToysRR · 持续更新中 · \(Date().formatted(.dateTime.year().month().day()))")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(ink.opacity(0.55))
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .background(Capsule().fill(Color.white.opacity(0.9)))
        }
        .padding(20)
        .frame(width: 1010)
        .background(
            RoundedRectangle(cornerRadius: 26)
                .fill(paper)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 26)
                .stroke(Color.white, lineWidth: 3)
        )
        .shadow(color: ink.opacity(0.14), radius: 18, y: 8)
    }

    /// 白色册页卡片
    private var bookCard: some View {
        RoundedRectangle(cornerRadius: 18)
            .fill(Color.white)
            .overlay(
                RoundedRectangle(cornerRadius: 18)
                    .stroke(ink.opacity(0.05), lineWidth: 1)
            )
    }
}

struct IOSReleaseNotesView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var themeService = AnimeThemeService.shared

    private var sakuraPink: Color { themeService.accentColor() }
    private var lavenderDream: Color { Color(hex: themeService.currentToken.gradientEnd) }
    private var mintCyan: Color { themeService.glowColor() }
    private var pastelYellow: Color { themeService.warmAccentColor() }

    var body: some View {
        NavigationStack {
            ZStack {
                themeService.backgroundPrimary().ignoresSafeArea()

                ScrollView {
                    releaseNotesContent
                        .padding(16)
                        // 全屏呈现时限宽居中
                        .frame(maxWidth: 720)
                        .frame(maxWidth: .infinity)
                }
            }
            .navigationTitle("版本更新日志")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(themeService.backgroundPrimary(), for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("完成") { dismiss() }
                        .foregroundStyle(sakuraPink)
                }
            }
        }
    }

    /// 版本日志完整内容（不含滚动容器，供分享长图渲染复用）
    var releaseNotesContent: some View {
        VStack(alignment: .leading, spacing: 20) {
        ForEach(Array(NIOAboutReleases.all.enumerated()), id: \.offset) { _, release in
            versionSection(release)
                .transition(.opacity)
        }

        }
    }

    private func versionSection(_ release: NIOAboutRelease) -> some View {
        let version = release.version
        let date = release.date
        let isLatest = release.isLatest
        let items = release.items
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                HStack(spacing: 6) {
                    Text(version)
                        .font(.system(size: 15, weight: .heavy, design: .rounded))
                        .foregroundStyle(NIOThemePaint.text)

                    if isLatest {
                        Text("当前最新 ✨")
                            .font(.system(size: 10, weight: .bold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(sakuraPink)
                            .foregroundStyle(Color.white)
                            .clipShape(Capsule())
                    }
                }

                Spacer()

                Text(date)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(NIOThemePaint.text.opacity(0.45))
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            ForEach(items, id: \.category) { item in
                VStack(alignment: .leading, spacing: 6) {
                    Text(item.category)
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(mintCyan)

                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(item.points, id: \.self) { pt in
                            HStack(alignment: .top, spacing: 6) {
                                Text("•")
                                    .foregroundStyle(lavenderDream)
                                Text(pt)
                                    .font(.system(size: 11))
                                    .foregroundStyle(NIOThemePaint.text.opacity(0.85))
                                    .lineSpacing(2)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(NIOThemePaint.fill)
                .clipShape(RoundedRectangle(cornerRadius: 10))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(NIOThemePaint.fill)
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .overlay(
            RoundedRectangle(cornerRadius: 16)
                .stroke(isLatest ? sakuraPink.opacity(0.4) : NIOThemePaint.fill, lineWidth: 1)
        )
    }
}

