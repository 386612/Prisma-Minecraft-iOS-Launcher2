# LiveContainer JIT helper (fork addition)

This fork adds a classic-NSExtension JIT helper so Prisma's built-in JIT
works when Prisma runs as a LiveContainer guest (LiveContainer 3.8.13+,
Helper Process Support).

- `PlugIns/PrismaLCJITHelper.appex` is embedded by the Makefile
  `jit_helper`/`payload` steps. Its principal class
  (`Natives/stikjit/integration/Helper/PrismaLCJITHelper.swift`) runs the
  same `StikJIT.enableJIT` chain as the ExtensionFoundation helper.
- `StikDebugViewController` routes the builtin track to this helper when
  running as an LC guest, instead of the Task302 structural refusal.
- `PLJITGate` no longer degrades an explicit `builtin` enabler selection
  to the `stikjit://` deep link when the LC helper and a pairing file are
  present.

Requirements on device: Helper Process Support ON for Prisma in
LiveContainer, fullscreen launch, pairing file imported in Prisma,
LocalDevVPN ON. JIT enabler: Auto or Built-in.
