import SwiftUI

// MARK: - 蔚来社区推荐帖流（官方 App「社区」首页推荐的端上移植）
//
// 每次打开即拉取最新推荐 feed（与官方 App 行为一致），
// 帖子卡片支持封面/作者/互动数展示与分享链接跳转；
// 网关未命中时显示诊断信息便于端点调整。

struct IOSNIOCommunityView: View {
    @ObservedObject private var service = NIOCommunityService.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if service.posts.isEmpty && service.isLoading {
                    VStack(spacing: 12) {
                        ProgressView()
                        Text("正在拉取社区推荐…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if service.posts.isEmpty {
                    NIOCommunityEmptyView()
                } else {
                    postList
                }
            }
            .navigationTitle("蔚来社区")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Task { await service.refresh() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .disabled(service.isLoading)
                }
            }
            .overlay(alignment: .bottom) {
                if let msg = service.statusMessage, !service.posts.isEmpty {
                    Text(msg)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(.ultraThinMaterial, in: Capsule())
                        .padding(.bottom, 8)
                }
            }
            .task {
                // 每次打开即刷新，模拟官方 App 首页推荐流
                await service.refresh()
            }
        }
    }

    private var postList: some View {
        ScrollView {
            LazyVStack(spacing: 12) {
                if let at = service.lastFetchedAt {
                    HStack(spacing: 6) {
                        Image(systemName: "dot.radiowaves.right")
                            .foregroundStyle(.secondary)
                        Text("更新于 \(at.formatted(date: .abbreviated, time: .shortened)) · \(service.posts.count) 条推荐")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                    .padding(.horizontal, 4)
                }
                ForEach(service.posts) { post in
                    NIOCommunityPostCard(post: post)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .refreshable {
            await service.refresh()
        }
    }
}

// MARK: - 空态（含诊断信息）

private struct NIOCommunityEmptyView: View {
    @ObservedObject private var service = NIOCommunityService.shared

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "newspaper")
                .font(.system(size: 40))
                .foregroundStyle(.secondary)
            Text("暂未拉取到推荐帖")
                .font(.headline)
            Text(service.statusMessage ?? "社区网关由官方服务端配置下发，命中失败时会尝试全部候选网关")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
            Button("重试") {
                Task { await service.refresh() }
            }
            .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - 帖子卡片

struct NIOCommunityPostCard: View {
    let post: NIOCommunityPost

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                if let avatar = post.avatarURL {
                    AsyncImage(url: avatar) { image in
                        image.resizable().scaledToFill()
                    } placeholder: {
                        Image(systemName: "person.crop.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .frame(width: 30, height: 30)
                    .clipShape(Circle())
                } else {
                    Image(systemName: "person.crop.circle.fill")
                        .font(.system(size: 24))
                        .foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(post.authorName.isEmpty ? "蔚来用户" : post.authorName)
                        .font(.footnote.weight(.semibold))
                        .lineLimit(1)
                    if !post.cardType.isEmpty {
                        Text(post.cardType)
                            .font(.system(size: 9))
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if !post.recommendReason.isEmpty {
                    Text(post.recommendReason)
                        .font(.system(size: 9, weight: .medium))
                        .foregroundStyle(.tint)
                        .lineLimit(1)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Color.accentColor.opacity(0.12), in: Capsule())
                }
            }

            if !post.title.isEmpty {
                Text(post.title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(2)
            }
            if !post.summary.isEmpty {
                Text(post.summary)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
            }
            if let cover = post.coverURL {
                AsyncImage(url: cover) { image in
                    image.resizable().scaledToFill()
                } placeholder: {
                    Rectangle()
                        .fill(Color.secondary.opacity(0.1))
                        .overlay {
                            Image(systemName: "photo")
                                .foregroundStyle(.tertiary)
                        }
                }
                .frame(height: 160)
                .frame(maxWidth: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            }

            HStack(spacing: 16) {
                Label("\(post.likeCount)", systemImage: "hand.thumbsup")
                Label("\(post.commentCount)", systemImage: "bubble.left")
                Label("\(post.viewCount)", systemImage: "eye")
                Spacer()
                if let link = post.shareLink, let url = URL(string: link) {
                    Link(destination: url) {
                        Image(systemName: "arrow.up.forward.square")
                            .font(.footnote)
                    }
                }
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
        .padding(14)
        .background(Color.secondary.opacity(0.06))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(NIOThemePaint.stroke, lineWidth: 1))
    }
}
