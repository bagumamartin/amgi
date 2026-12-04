# Rive Mascot Assets (`ReviewFeature`)

Export your Rive runtime file from `Rive.app` straight into this folder as:

- `squirrel_bury.riv`

`ReviewFeature` processes `Resources/` via `Bundle.module`, and `SquirrelRiveHeroView` automatically discovers `squirrel_bury.riv` at runtime (falling back cleanly to the built-in placeholder if the `.riv` is not yet exported).

See `Design/Rive/SquirrelBury/RIG_SPEC.md` for the exact Artboard, State Machine, input, and Rive Event names expected by `SquirrelMascotContract.swift`.
