// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Meltype Contributors

import Foundation

/// 空白キーの長押し操作:
/// - 長押し後の左右ドラッグ: カーソル移動 / 変換中の文節伸縮 (Shift + Left/Right)
/// - 上下スワイプ: 日本語 ⇔ 英数モード切替
public struct SpaceGestureTracker: Sendable {
    public static let longPressMs: Int64 = 300
    public static let defaultStepPoints: Double = 12.0
    public static let verticalSwipeThresholdPoints: Double = 24.0

    public enum EndOutcome: Sendable, Equatable {
        case normalTap
        case consumedHorizontalSlide
        case verticalLanguageSwipe
    }

    private let stepPoints: Double
    private var pressed = false
    private var downX: Double = 0
    private var downY: Double = 0
    private var lastX: Double = 0
    private var lastY: Double = 0
    private var downTimeMs: Int64 = 0
    private var slopPoints: Double = 8.0
    private var movedBeforeLongPress = false
    private var anchorX: Double = 0

    public private(set) var isHorizontalActive = false

    public init(stepPoints: Double = Self.defaultStepPoints) {
        self.stepPoints = max(1.0, stepPoints)
    }

    public mutating func begin(x: Double, y: Double, slopPoints: Double = 8.0, timeMs: Int64) {
        pressed = true
        isHorizontalActive = false
        movedBeforeLongPress = false
        downX = x
        downY = y
        lastX = x
        lastY = y
        self.slopPoints = slopPoints
        downTimeMs = timeMs
    }

    /// 長押し時間に達したときに呼ぶ。横スライド操作に入ったら true。
    public mutating func activateLongPress(timeMs: Int64) -> Bool {
        guard pressed, !isHorizontalActive, !movedBeforeLongPress,
              timeMs - downTimeMs >= Self.longPressMs else {
            return false
        }
        isHorizontalActive = true
        anchorX = lastX
        return true
    }

    /// 指が動いたときの横ステップ数 (右が正、左が負)。横スライド未開始なら 0。
    public mutating func move(x: Double, y: Double) -> Int {
        guard pressed else { return 0 }
        lastX = x
        lastY = y
        if !isHorizontalActive {
            let dx = x - downX
            let dy = y - downY
            if dx * dx + dy * dy >= slopPoints * slopPoints {
                movedBeforeLongPress = true
            }
            return 0
        }
        let steps = Int((x - anchorX) / stepPoints)
        if steps != 0 {
            anchorX += Double(steps) * stepPoints
        }
        return steps
    }

    public mutating func end() -> EndOutcome {
        guard pressed else { return .normalTap }
        let wasHorizontal = isHorizontalActive
        let dy = lastY - downY
        let dx = lastX - downX
        cancel()

        if wasHorizontal {
            return .consumedHorizontalSlide
        }
        if abs(dy) >= Self.verticalSwipeThresholdPoints && abs(dy) > abs(dx) {
            return .verticalLanguageSwipe
        }
        return .normalTap
    }

    public mutating func cancel() {
        pressed = false
        isHorizontalActive = false
    }
}
