import SwiftUI

/// 图片查看器（ImageViewerActivity 移植：黑底、缩放、双击复位）
struct ImageViewerScreen: View {
    let url: URL
    @Environment(\.dismiss) private var dismiss
    @State private var scale: CGFloat = 1
    @State private var lastScale: CGFloat = 1

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let img = UIImage(contentsOfFile: url.path) {
                Image(uiImage: img)
                    .resizable()
                    .scaledToFit()
                    .scaleEffect(scale)
                    .gesture(
                        MagnificationGesture()
                            .onChanged { v in scale = min(max(lastScale * v, 1), 6) }
                            .onEnded { _ in lastScale = scale }
                    )
                    .onTapGesture(count: 2) {
                        withAnimation {
                            scale = 1
                            lastScale = 1
                        }
                    }
            } else {
                Text("无法加载图片")
                    .foregroundColor(.white)
            }
            VStack {
                HStack {
                    Icon(name: "ic_control_back", size: 24, tint: .white)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                        .onTapGesture { dismiss() }
                    Spacer()
                }
                Spacer()
            }
            .padding(.horizontal, 8)
        }
        .statusBarHidden(true)
    }
}

/// 文本查看器（TextViewerActivity 移植：UTF-8 优先，GBK/GB18030 兜底）
struct TextViewerScreen: View {
    let url: URL
    @Environment(\.dismiss) private var dismiss
    @State private var text: String = ""

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Text(url.lastPathComponent)
                    .font(.system(size: 16, weight: .bold))
                    .foregroundColor(C.textMain)
                    .lineLimit(1)
                    .padding(.horizontal, 44)
                HStack {
                    Icon(name: "ic_control_back", size: 24)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                        .onTapGesture { dismiss() }
                    Spacer()
                }
                .padding(.leading, 4)
            }
            .frame(height: 48)
            .background(Color.white)
            Hairline()
            ScrollView {
                Text(text)
                    .font(.system(size: 13, design: .monospaced))
                    .foregroundColor(C.textMain)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
                    .textSelection(.enabled)
            }
            .background(Color.white)
        }
        .background(Color.white.ignoresSafeArea())
        .onAppear { load() }
    }

    private func load() {
        if let s = try? String(contentsOf: url, encoding: .utf8) {
            text = s
            return
        }
        if let data = try? Data(contentsOf: url) {
            let cfEnc = CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
            let enc = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cfEnc))
            if let s = String(data: data, encoding: enc) {
                text = s
                return
            }
        }
        text = "（无法解码：非 UTF-8 / GBK 文本）"
    }
}
