#!/bin/bash
# Host-side runner placeholder for the ArkTS compiler.
#
# The compiler executes in the Ark runtime (JIT'd), which ships on-device; a
# host Ark VM is not part of the SDK slice. Wire the launcher here — an ark
# VM invocation or an on-device harness over hdc — before the parity gate's
# compare/check modes can run. Until then the harness reports this runner
# unavailable and fails cleanly.
echo "DEAL_ARKTS runner not wired (see arkts/MILESTONE.md)" >&2
exit 2
