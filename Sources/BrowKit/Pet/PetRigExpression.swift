// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation

/// The face as it is drawn at the strip's size: 0.4 pt of a brow does not read there, so below the
/// panel's scale every expression is pushed further from the neutral face, and in the panel, twice the
/// size, it is as posed.
enum PetRigExpression {
    /// How much further, at scale 1 and below.
    static let push = 0.35

    static func raise(_ p: inout PetBody) {
        let k = 1 + push * PetCurve.clamp(2 - p.size, 0, 1)
        guard k > 1 else { return }
        p.browLiftL *= k; p.browLiftR *= k
        // Anger slopes further; a pleading slope is left as posed: it is the hungry pet's one step from sad.
        p.browTiltL = max(-0.8, p.browTiltL < 0 ? p.browTiltL * k : p.browTiltL)
        p.browTiltR = max(-0.8, p.browTiltR < 0 ? p.browTiltR * k : p.browTiltR)
        p.eyeSize = 1 + (p.eyeSize - 1) * (1 + 0.6 * (k - 1))
        // The mouth's rest is a soft smile of 0.42.
        p.smile = PetCurve.clamp(0.42 + (p.smile - 0.42) * k, -1.2, 1.25)
        p.mouthWide = p.mouthWide * (1 + 0.25 * (k - 1))
    }
}
