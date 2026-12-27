import GameController

#if os(iOS)

/// A game controller and a hardware keyboard, read once a frame while walking, mapped as the
/// desktop client maps them: WASD or the left stick to move, the arrows or the right stick to
/// turn, Space or A to jump (up while flying), C or B down, F or Y to fly, Shift or a pressed
/// left stick to run, and V or a pressed right stick for first or third person.
struct GameInput {
    /// What the devices ask for this frame.
    struct Frame: Equatable {
        /// Forwards and right, each -1 to 1.
        var move: SIMD2<Double> = .zero
        /// Turning right and looking up, each -1 to 1 (a rate).
        var look: SIMD2<Double> = .zero
        var run = false
        /// Up (1) or down (-1), while flying.
        var vertical: Double = 0
        /// Pressed since the last frame.
        var jump = false
        var toggleFly = false
        var toggleView = false
    }

    private var held: Set<String> = []

    /// Reads the devices. Buttons count as pressed once, when they go down.
    @MainActor mutating func read() -> Frame {
        var frame = Frame()
        var now: Set<String> = []

        if let keyboard = GCKeyboard.coalesced?.keyboardInput {
            func down(_ key: GCKeyCode) -> Bool { keyboard.button(forKeyCode: key)?.isPressed ?? false }
            if down(.keyW) { frame.move.x += 1 }
            if down(.keyS) { frame.move.x -= 1 }
            if down(.keyD) { frame.move.y += 1 }
            if down(.keyA) { frame.move.y -= 1 }
            // Desktop: up and down move, left and right turn.
            if down(.upArrow) { frame.move.x += 1 }
            if down(.downArrow) { frame.move.x -= 1 }
            if down(.rightArrow) { frame.look.x += 1 }
            if down(.leftArrow) { frame.look.x -= 1 }
            if down(.leftShift) || down(.rightShift) { frame.run = true }
            if down(.spacebar) { frame.vertical += 1; now.insert("jump") }
            if down(.keyC) { frame.vertical -= 1 }
            if down(.keyF) { now.insert("fly") }
            if down(.keyV) { now.insert("view") }
        }

        for controller in GCController.controllers() {
            guard let pad = controller.extendedGamepad else { continue }
            let left = pad.leftThumbstick, right = pad.rightThumbstick
            frame.move += SIMD2(Double(left.yAxis.value), Double(left.xAxis.value))
            frame.move += SIMD2(Double(pad.dpad.yAxis.value), Double(pad.dpad.xAxis.value))
            frame.look += SIMD2(Double(right.xAxis.value), Double(right.yAxis.value))
            if pad.leftThumbstickButton?.isPressed ?? false { frame.run = true }
            if pad.buttonA.isPressed { frame.vertical += 1; now.insert("jump") }
            if pad.buttonB.isPressed { frame.vertical -= 1 }
            // Desktop's gamepad: the right trigger rises and the left one sinks.
            frame.vertical += Double(pad.rightTrigger.value) - Double(pad.leftTrigger.value)
            if pad.buttonY.isPressed { now.insert("fly") }
            if pad.rightThumbstickButton?.isPressed ?? false { now.insert("view") }
        }

        frame.jump = now.contains("jump") && !held.contains("jump")
        frame.toggleFly = now.contains("fly") && !held.contains("fly")
        frame.toggleView = now.contains("view") && !held.contains("view")
        held = now

        let length = (frame.move * frame.move).sum().squareRoot()
        if length > 1 { frame.move /= length }
        frame.look = SIMD2(min(max(frame.look.x, -1), 1), min(max(frame.look.y, -1), 1))
        frame.vertical = min(max(frame.vertical, -1), 1)
        return frame
    }
}
#endif
