import SwiftUI

/** start animation (~2 s): Chad face, "Chad Audio", "by Xanthane" and a loading bar – shown over the app while it loads */
struct SplashView: View {
    @State private var appear = false
    @State private var progress: CGFloat = 0
    @State private var pulse = false

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            RadialGradient(colors: [Color.white.opacity(0.10), .clear], center: .center, startRadius: 0, endRadius: 260)
                .ignoresSafeArea()
                .opacity(appear ? 1 : 0)

            VStack(spacing: 22) {
                Image("ChadFace")
                    .resizable().scaledToFill()
                    .frame(width: 124, height: 124)
                    .clipShape(Circle())
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.35), lineWidth: 1))
                    .shadow(color: .white.opacity(pulse ? 0.35 : 0.12), radius: pulse ? 28 : 14)
                    .scaleEffect(appear ? 1 : 0.82)

                VStack(spacing: 6) {
                    Text("Chad Audio Pro")
                        .font(.system(size: 34, weight: .bold))
                        .foregroundStyle(.white)
                    Text("by Xanthane")
                        .font(.system(size: 13, weight: .semibold))
                        .tracking(2.4)
                        .textCase(.uppercase)
                        .foregroundStyle(.white.opacity(0.55))
                }
                .offset(y: appear ? 0 : 10)

                VStack(spacing: 10) {
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.white.opacity(0.12))
                            Capsule().fill(Color.white)
                                .frame(width: geo.size.width * progress)
                                .shadow(color: .white.opacity(0.6), radius: 6)
                        }
                    }
                    .frame(width: 150, height: 3)
                    Text("Loading …")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white.opacity(0.45))
                }
                .padding(.top, 8)
            }
            .opacity(appear ? 1 : 0)
        }
        .onAppear {
            withAnimation(.spring(response: 0.6, dampingFraction: 0.8)) { appear = true }
            withAnimation(.easeInOut(duration: 1.8)) { progress = 1 }
            withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) { pulse = true }
        }
    }
}
