import SwiftUI

/** start screen, kept plain: black, the icon, the name – and "by Xanthane" small at the bottom (like "from …"
 *  under system apps). No glow, no pulse, no loading bar; it just fades in. */
struct SplashView: View {
    @State private var appear = false

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            VStack(spacing: 14) {
                Image("ChadFace")
                    .resizable().scaledToFill()
                    .saturation(0)
                    .frame(width: 76, height: 76)
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                Text("Chad Audio")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .opacity(appear ? 1 : 0)

            VStack {
                Spacer()
                Text("by Xanthane")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white.opacity(0.4))
                    .padding(.bottom, 24)
            }
            .opacity(appear ? 1 : 0)
        }
        .onAppear {
            withAnimation(.easeOut(duration: 0.5)) { appear = true }
        }
    }
}
