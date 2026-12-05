import SwiftUI

/// What shows the camera on Connect. The real scanner needs a device; this protocol keeps the
/// screen independent of it. Call `onCode` with the scanned link.
@MainActor
public protocol CodeScanner {
    func makeView(onCode: @escaping @MainActor (String) -> Void) -> AnyView
}

/// The mockup's camera well: a dim QR code inside the four corner marks. Scans nothing.
public struct PlaceholderCodeScanner: CodeScanner {
    public init() {}
    public func makeView(onCode: @escaping @MainActor (String) -> Void) -> AnyView {
        AnyView(QRPlaceholder())
    }
}

/// Connect to your Mac (.pair): the wordmark, the heading, why, the camera, two steps, "Paste a
/// link instead", and the fine print at the foot.
public struct ConnectScreen: View {
    let scanner: any CodeScanner
    /// Hands a link (scanned or pasted) to pairing; returns a sentence when it didn't work.
    let onLink: @MainActor (String) async -> String?
    @Environment(\.palette) private var palette
    private let pasting: State<Bool>
    private let problem: State<String?>
    @ScaledMetric(relativeTo: .body) private var stepChip: CGFloat = 21

    public init(scanner: any CodeScanner = PlaceholderCodeScanner(), onLink: @escaping @MainActor (String) async -> String?) {
        self.scanner = scanner
        self.onLink = onLink
        pasting = State(initialValue: false)
        problem = State(initialValue: nil)
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text(AppIdentity.displayName)
                    .inboxFont(.row, weight: 650)
                    .foregroundStyle(palette.muted)
                Text(Words.connectTitle)
                    .inboxFont(.display, weight: 680)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 14)
                    .padding(.bottom, 10)
                    .accessibilityAddTraits(.isHeader)
                Text(Words.connectLead)
                    .inboxFont(.lead)
                    .foregroundStyle(palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
                scanner.makeView { link in Task { await submit(link) } }
                    .frame(width: 274, height: 274)
                    .background(palette.cameraWell)
                    .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
                    .frame(maxWidth: .infinity)
                    .padding(.top, 26)
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel("Camera, for the code on your Mac")
                VStack(alignment: .leading, spacing: 0) {
                    step(1, Words.connectStep1)
                    step(2, Words.connectStep2)
                }
                .padding(.top, 24)
                if let problem = problem.wrappedValue {
                    Text(problem)
                        .inboxFont(.small)
                        .foregroundStyle(palette.danger)
                        .padding(.top, 12)
                }
                Button {
                    pasting.wrappedValue = true
                } label: {
                    Text(Words.pasteLink)
                        .inboxFont(.row, weight: 600)
                        .foregroundStyle(palette.ink)
                        .frame(maxWidth: .infinity, minHeight: 46)
                        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(palette.hairline, lineWidth: 1))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.top, 20)
            }
            .padding(.horizontal, 28)
            .padding(.top, 26)
        }
        .background(palette.page)
        .safeAreaInset(edge: .bottom) {
            Text(Words.codeFinePrint)
                .inboxFont(.meta)
                .foregroundStyle(palette.faint)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 28)
                .padding(.bottom, 6)
                .background(palette.page)
        }
        .sheet(isPresented: pasting.projectedValue) {
            PasteLinkSheet { link in
                let result = await onLink(link)
                if result == nil { pasting.wrappedValue = false }
                return result
            }
            .inboxTheme()
            #if os(iOS)
            .presentationDetents([.medium])
            #endif
        }
    }

    private func submit(_ link: String) async {
        problem.wrappedValue = await onLink(link)
    }

    /// .steps li: a 21 pt numbered chip, 12 to the words, 6 above and below.
    private func step(_ n: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(String(n))
                .inboxFont(.count, weight: 650)
                .foregroundStyle(palette.muted)
                .frame(width: stepChip, height: stepChip)
                .background(palette.fill, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .accessibilityHidden(true)
            Text(text)
                .inboxFont(.step)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Step \(n): \(text)")
    }
}

struct PasteLinkSheet: View {
    let submit: @MainActor (String) async -> String?
    @Environment(\.palette) private var palette
    private let link: State<String>
    private let problem: State<String?>
    private let busy: State<Bool>

    init(submit: @escaping @MainActor (String) async -> String?) {
        self.submit = submit
        link = State(initialValue: "")
        problem = State(initialValue: nil)
        busy = State(initialValue: false)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(Words.pasteLink)
                .inboxFont(.bandTitle, weight: 600)
                .accessibilityAddTraits(.isHeader)
            TextField("Link from your Mac", text: link.projectedValue)
                .inboxFont(.row)
                .padding(.horizontal, 12)
                .frame(minHeight: 44)
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(problem.wrappedValue == nil ? palette.hairline : palette.danger, lineWidth: 1))
                #if os(iOS)
                .textInputAutocapitalization(.never)
                .keyboardType(.URL)
                .autocorrectionDisabled()
                #endif
            if let why = problem.wrappedValue {
                Text(why).inboxFont(.small).foregroundStyle(palette.danger)
            }
            Button("Continue") {
                busy.wrappedValue = true
                Task {
                    problem.wrappedValue = await submit(link.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines))
                    busy.wrappedValue = false
                }
            }
            .buttonStyle(ChipButtonStyle())
            .disabled(link.wrappedValue.trimmingCharacters(in: .whitespaces).isEmpty || busy.wrappedValue)
            Spacer()
        }
        .padding(24)
        .background(palette.page)
    }
}

/// The mockup's QR: 25 × 25 modules of 6 pt from its seeded generator (s = 7, LCG), three
/// finder squares, dimmed to half and turned 4°, inside four 34 pt corner marks.
struct QRPlaceholder: View {
    static let modules: [Bool] = {
        var s: UInt64 = 7
        func r() -> Double {
            s = (s &* 1_103_515_245 &+ 12345) & 0x7FFF_FFFF
            return Double(s) / Double(0x7FFF_FFFF)
        }
        func finder(_ x: Int, _ y: Int, _ ox: Int, _ oy: Int) -> Bool? {
            let a = x - ox, b = y - oy
            if a < 0 || b < 0 || a > 6 || b > 6 { return nil }
            return a == 0 || a == 6 || b == 0 || b == 6 || (a > 1 && a < 5 && b > 1 && b < 5)
        }
        var out: [Bool] = []
        for y in 0..<25 {
            for x in 0..<25 {
                let f = finder(x, y, 0, 0) ?? finder(x, y, 18, 0) ?? finder(x, y, 0, 18)
                let quiet = (x < 8 && y < 8) || (x > 16 && y < 8) || (x < 8 && y > 16)
                out.append(f ?? (quiet ? false : r() > 0.52))
            }
        }
        return out
    }()

    var body: some View {
        ZStack {
            Canvas { ctx, size in
                let cell: CGFloat = 6
                let origin = CGPoint(x: (size.width - cell * 25) / 2, y: (size.height - cell * 25) / 2)
                for (i, on) in Self.modules.enumerated() where on {
                    let rect = CGRect(x: origin.x + CGFloat(i % 25) * cell, y: origin.y + CGFloat(i / 25) * cell, width: cell, height: cell)
                    ctx.fill(Path(rect), with: .color(.white))
                }
            }
            .opacity(0.5)
            .rotationEffect(.degrees(-4))
            CornerMarks()
                .stroke(Color.white, style: StrokeStyle(lineWidth: 3, lineCap: .butt))
                .padding(34 + 1.5)
        }
        .accessibilityHidden(true)
    }
}

/// Four L-shaped marks, 34 pt a side, their outer corners rounded 12.
struct CornerMarks: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        let l: CGFloat = 34, r: CGFloat = 12
        // top-left
        p.move(to: CGPoint(x: rect.minX, y: rect.minY + l))
        p.addLine(to: CGPoint(x: rect.minX, y: rect.minY + r))
        p.addQuadCurve(to: CGPoint(x: rect.minX + r, y: rect.minY), control: CGPoint(x: rect.minX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.minX + l, y: rect.minY))
        // top-right
        p.move(to: CGPoint(x: rect.maxX - l, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX - r, y: rect.minY))
        p.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.minY + r), control: CGPoint(x: rect.maxX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + l))
        // bottom-left
        p.move(to: CGPoint(x: rect.minX, y: rect.maxY - l))
        p.addLine(to: CGPoint(x: rect.minX, y: rect.maxY - r))
        p.addQuadCurve(to: CGPoint(x: rect.minX + r, y: rect.maxY), control: CGPoint(x: rect.minX, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.minX + l, y: rect.maxY))
        // bottom-right
        p.move(to: CGPoint(x: rect.maxX - l, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.maxX - r, y: rect.maxY))
        p.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.maxY - r), control: CGPoint(x: rect.maxX, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - l))
        return p
    }
}
