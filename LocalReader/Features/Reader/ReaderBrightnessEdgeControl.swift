import SwiftUI
import UIKit

/// Invisible left-edge vertical drag area for brightness. It is only 24pt wide
/// and ignores horizontal gestures, so bottom swipe-dismiss and PDF/EPUB body
/// scrolling keep working normally.
struct ReaderBrightnessEdgeControl: View {
    @State private var startBrightness: CGFloat?
    @State private var hudValue: Double?
    @State private var hudVisible = false

    var body: some View {
        GeometryReader { proxy in
            Color.clear
                .contentShape(Rectangle())
                .frame(width: ReaderBrightnessPolicy.edgeWidth)
                .frame(maxHeight: .infinity)
                .gesture(
                    DragGesture(minimumDistance: 6, coordinateSpace: .global)
                        .onChanged { value in
                            if startBrightness == nil {
                                guard ReaderBrightnessPolicy.shouldAdjust(translation: value.translation) else { return }
                                startBrightness = UIScreen.main.brightness
                            }
                            guard let start = startBrightness else { return }
                            let next = ReaderBrightnessPolicy.adjustedBrightness(
                                start: start,
                                translationHeight: value.translation.height,
                                screenHeight: max(proxy.size.height, 1)
                            )
                            UIScreen.main.brightness = next
                            hudValue = Double(next)
                            withAnimation(.easeOut(duration: 0.12)) {
                                hudVisible = true
                            }
                        }
                        .onEnded { _ in
                            startBrightness = nil
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                                withAnimation(.easeOut(duration: 0.18)) {
                                    hudVisible = false
                                }
                            }
                        }
                )
                .frame(maxHeight: .infinity, alignment: .topLeading)
                .overlay(alignment: .leading) {
                    if hudVisible, let hudValue {
                        HStack(spacing: 6) {
                            Image(systemName: "sun.max.fill")
                                .font(.system(size: 14, weight: .semibold))
                            Text("\(Int((hudValue * 100).rounded()))%")
                                .font(.caption.monospacedDigit().weight(.semibold))
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(Color.black.opacity(0.68), in: Capsule())
                        .offset(x: 28)
                        .allowsHitTesting(false)
                    }
                }
        }
        .frame(width: ReaderBrightnessPolicy.edgeWidth)
        .ignoresSafeArea()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("左边缘上下滑动调节亮度")
        .accessibilityIdentifier("reader-brightness-edge")
    }
}
