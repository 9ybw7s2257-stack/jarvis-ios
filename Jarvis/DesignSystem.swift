import SwiftUI

/// 设计系统：照抄「饭耳」的视觉语言，再补我们自己的信息
/// 关键元素（来自其官方截图）：
///  - 主色：品牌蓝渐变（#2E5BFF → #1B3FCC）
///  - 卡片：白底、圆角 22、极轻阴影、内边距 16
///  - 元信息行：小灰字 + 右侧 chevron
///  - 人名 chip：浅绿 / 浅橙 / 浅蓝底 + 深色字
///  - 底部动作行：左滑/右滑 提示 + 两个按钮（蓝实心 + 白描边）
enum DS {
    static let blue = Color(red: 0.18, green: 0.36, blue: 1.0)
    static let blueDeep = Color(red: 0.11, green: 0.25, blue: 0.80)
    static let ink = Color(red: 0.09, green: 0.11, blue: 0.16)
    static let sub = Color(red: 0.42, green: 0.46, blue: 0.53)
    static let line = Color(red: 0.90, green: 0.92, blue: 0.95)
    static let canvas = Color(red: 0.96, green: 0.97, blue: 0.99)
    static let soft = Color(red: 0.95, green: 0.96, blue: 0.98)

    static var heroGradient: LinearGradient {
        LinearGradient(colors: [blue, blueDeep], startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    static let cardRadius: CGFloat = 22
}

/// 统一卡片容器
struct DSCard<Content: View>: View {
    var padding: CGFloat
    let content: Content

    init(padding: CGFloat = 16, @ViewBuilder content: () -> Content) {
        self.padding = padding
        self.content = content()
    }

    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.white)
            .clipShape(RoundedRectangle(cornerRadius: DS.cardRadius, style: .continuous))
            .shadow(color: Color.black.opacity(0.05), radius: 10, x: 0, y: 4)
    }
}

/// 元信息行：小灰字 + chevron
struct DSMetaRow: View {
    let text: String
    var body: some View {
        HStack(spacing: 4) {
            Text(text)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(DS.sub)
            Image(systemName: "chevron.right")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(DS.sub.opacity(0.6))
            Spacer()
        }
    }
}

/// 人名 chip
struct DSChip: View {
    let text: String
    var tone: Tone = .blue

    enum Tone { case blue, green, orange, gray }

    private var bg: Color {
        switch tone {
        case .blue: return Color(red: 0.90, green: 0.93, blue: 1.0)
        case .green: return Color(red: 0.88, green: 0.96, blue: 0.91)
        case .orange: return Color(red: 1.0, green: 0.95, blue: 0.87)
        case .gray: return Color(red: 0.93, green: 0.94, blue: 0.96)
        }
    }
    private var fg: Color {
        switch tone {
        case .blue: return DS.blueDeep
        case .green: return Color(red: 0.05, green: 0.45, blue: 0.25)
        case .orange: return Color(red: 0.62, green: 0.36, blue: 0.02)
        case .gray: return DS.sub
        }
    }

    var body: some View {
        Text(text)
            .font(.system(size: 13, weight: .semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(bg)
            .foregroundStyle(fg)
            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
    }
}

/// 主按钮（蓝实心）与次按钮（白底描边）
struct DSPrimaryButton: View {
    let title: String
    var icon: String? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let icon { Image(systemName: icon) }
                Text(title).font(.system(size: 15, weight: .semibold))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .background(DS.blue)
            .foregroundStyle(.white)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

struct DSSecondaryButton: View {
    let title: String
    var icon: String? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let icon { Image(systemName: icon) }
                Text(title).font(.system(size: 15, weight: .semibold))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .background(Color.white)
            .foregroundStyle(DS.ink)
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(DS.line, lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}
