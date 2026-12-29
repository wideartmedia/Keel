// Autor: Sebastian Jętczak
// Copyright © Sebastian Jętczak. Wszelkie prawa zastrzeżone.

import MetalKit
import KeelCore
import KeelEngine
import SwiftUI

struct PreviewView: NSViewRepresentable {
    let player: ClipPlayer
    let plan: StabilizationPlan?
    let mode: PreviewMode
    let divider: Double
    /// Piksele ekranu na piksel obrazu; nil dopasowuje obraz do widoku.
    let magnification: Double?
    let focus: CGPoint

    func makeCoordinator() -> Painter { Painter(player: player) }

    func makeNSView(context: Context) -> MTKView {
        let view = MTKView(frame: .zero, device: context.coordinator.renderer?.device)
        view.colorPixelFormat = PreviewRenderer.pixelFormat
        view.clearColor = MTLClearColor(red: Theme.previewLevel, green: Theme.previewLevel, blue: Theme.previewLevel, alpha: 1)
        view.preferredFramesPerSecond = 120
        view.delegate = context.coordinator
        return view
    }

    func updateNSView(_ view: MTKView, context: Context) {
        context.coordinator.update(self)
    }

    static func dismantleNSView(_ view: MTKView, coordinator: Painter) {
        view.isPaused = true
        view.delegate = nil
    }

    @MainActor
    final class Painter: NSObject, MTKViewDelegate {
        let renderer = try? PreviewRenderer()
        private let player: ClipPlayer
        private var wanted: PreviewView?
        private var current: (image: CVPixelBuffer, frame: Int)?
        private var generation = -1
        private var stale = true

        init(player: ClipPlayer) { self.player = player }

        func update(_ view: PreviewView) {
            (wanted, stale) = (view, true)
            if generation != player.generation { (generation, current) = (player.generation, nil) }
        }

        func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) { stale = true }

        func draw(in view: MTKView) {
            if let next = player.nextImage() { (current, stale) = (next, true) }
            // Bez zmian nie powstaje nowy obraz, więc zatrzymany podgląd nie obciąża GPU.
            guard stale, let renderer, let wanted, let plan = wanted.plan, let current,
                  CVPixelBufferGetWidth(current.image) == plan.width, let layer = view.layer as? CAMetalLayer else { return }
            layer.colorspace = PreviewRenderer.colorSpace(of: current.image)
            guard let drawable = view.currentDrawable else { return }
            do {
                try renderer.draw(current.image, frame: current.frame, plan: plan, mode: wanted.mode, divider: wanted.divider,
                                  magnification: wanted.magnification, focus: wanted.focus, background: Theme.previewLevel,
                                  pixelsPerPoint: Double(view.window?.backingScaleFactor ?? 2), to: drawable)
                stale = false
            } catch {
                player.pause()
            }
        }
    }
}
