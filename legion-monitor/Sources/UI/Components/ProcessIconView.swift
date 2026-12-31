import AppKit
import SwiftUI

struct ProcessIconView: View {
    let pid: Int32
    let executablePath: String
    let appBundlePath: String?
    let category: ProcessCategory
    var size: CGFloat = 18

    private var resolvedImage: NSImage? {
        ProcessIconCache.shared.icon(
            for: pid,
            executablePath: executablePath,
            appBundlePath: appBundlePath,
            category: category
        )
    }

    var body: some View {
        Group {
            if let image = resolvedImage {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: size, height: size)
                    .clipShape(RoundedRectangle(cornerRadius: max(3, size * 0.22), style: .continuous))
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: max(3, size * 0.22), style: .continuous)
                        .fill(fallbackColor.opacity(0.16))
                    Image(systemName: fallbackSymbol)
                        .font(.system(size: max(8, size * 0.56), weight: .semibold))
                        .foregroundStyle(fallbackColor)
                }
                .frame(width: size, height: size)
            }
        }
    }

    private var fallbackSymbol: String {
        switch category {
        case .app: return "app.fill"
        case .background: return "terminal.fill"
        case .system: return "gearshape.fill"
        }
    }

    private var fallbackColor: Color {
        switch category {
        case .app: return MonitorTheme.Colors.cpu
        case .background: return MonitorTheme.Colors.memory
        case .system: return MonitorTheme.Colors.gpu
        }
    }
}
