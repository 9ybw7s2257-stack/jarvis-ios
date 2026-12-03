import SwiftUI

/// 骨架屏：加载时给出"有形状"的占位，替代白纸+文字
struct SkeletonCard: View {
    var lines: Int = 3

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            RoundedRectangle(cornerRadius: 6)
                .fill(Color(.tertiarySystemFill))
                .frame(width: 120, height: 14)
            ForEach(0..<lines, id: \.self) { i in
                RoundedRectangle(cornerRadius: 5)
                    .fill(Color(.quaternarySystemFill))
                    .frame(height: 12)
                    .padding(.trailing, CGFloat(i % 2 == 0 ? 40 : 90))
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .redacted(reason: .placeholder)
    }
}
