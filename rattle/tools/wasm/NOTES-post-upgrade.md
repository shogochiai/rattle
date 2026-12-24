# `canister_pre_upgrade` and `canister_post_upgrade`

The tool now exports functions named `canister_pre_upgrade` and `canister_post_upgrade` under those names, as it does
`canister_init`.

## What each hook guards

An upgrade runs two hooks, from two modules: first `canister_pre_upgrade` of the **installed** module, on the old
instance, then `canister_post_upgrade` of the **incoming** module, on the new one. A trap in either refuses the
upgrade, and the canister keeps the module and the state it had.

- A trapping `canister_post_upgrade` refuses every upgrade **to** its module. It doesn't guard a canister that runs
  that module: an upgrade from it to a module without the hook doesn't run it, and succeeds, with a fresh state.
- A trapping `canister_pre_upgrade` refuses every upgrade **of** a canister that runs its module, to any module. It is
  the hook that guards the installed state.

Neither is absolute. The controllers can still:
- upgrade with `skip_pre_upgrade` (a flag of `install_code`'s upgrade mode), which doesn't run the installed
  module's `canister_pre_upgrade`;
- reinstall the canister, which runs neither hook and `canister_init` of the new module, on a fresh state;
- uninstall it, which runs no hook.

## What changed

- `export_name` in `src/canister.rt` takes `canister_pre_upgrade` and `canister_post_upgrade`. The rules are the
  ones for every entry point: no parameters, a result of `()`, and no two entry points with one export name. Every
  other `canister_` name that isn't an update or a query is still refused.
- The runner (`canisters/runner`) has `upgrade ID MODULE ARGUMENT`, which passes when PocketIC accepts the upgrade,
  and `... refused TEXT`, which passes when PocketIC refuses it with a message that contains `TEXT`. With
  `skip_pre_upgrade` after the argument, the upgrade sets that flag: `upgrade_canister` of the `pocket-ic` crate
  doesn't offer it, so the runner calls the management canister's `install_code` itself, with the flag, as
  `upgrade_canister` does without it.

## What the hooks need beyond their export

Nothing. The tool treats `canister_init` as one more entry point: the walk starts from it, it is exported, and that
is all. It has no prologue that the others lack, and the tool adds no start function.
- `canister_post_upgrade` runs first in a new instance of the new module, as `canister_init` does after an install.
  What it finds comes from the module itself: the stack pointer's global and the heap's start are globals with their
  initial values, statics are data segments, and the page runtime's state is a static.
- `canister_pre_upgrade` runs on the installed instance, as one more message to it: it finds the state that the
  canister's methods left, as an update does.

The canister keeps nothing across an upgrade, as the backend has no stable memory.

## Tests

- `upgrade_trap.rt`: its `canister_post_upgrade` traps. Set to 7, an upgrade to the same module is refused with the
  trap's message, and get gives 7; a later update works. Then an upgrade from it to `upgrade_mark` succeeds, and get
  gives 42: the limit of a trapping `post_upgrade`.
- `upgrade_guard.rt`: its `canister_pre_upgrade` traps. Set to 7, an upgrade to `upgrade_mark`, whose own hooks
  return, is refused with the trap's message, and get gives 7; a later update works. Then the same upgrade with
  `skip_pre_upgrade` succeeds, and get gives 42.
- `upgrade_mark.rt`: its `canister_pre_upgrade` returns and its `canister_post_upgrade` sets the value to 42. Set to
  7, an upgrade to itself runs both hooks, and get gives 42.
- `refuses_entry` is as it was: an unknown `canister_` name, `canister_heartbeat`, is refused on both paths. The
  test `refuses_pre_upgrade` is gone, as the tool exports that hook now.
- The three canisters are in `check.sh`, on every path.

## Same bytes

Every module that the branch's base (`wasm-backend` at 0a95c5607) built with `bazel build //tools/wasm/...` was built
again on this branch: 241 modules, all the same bytes. (An earlier count of 247 here took in six modules of other
branches that were left in `bazel-bin`; they aren't built on this branch.)

## Checks at the tip

`bazel test //tools/wasm/...` 305 pass, `tests/check.sh` 392 ok, `canisters/check.sh` 1021 ok, and the runner's unit
test passes. DFINITY's ICRC-1 suite needs the ledger, which isn't on this branch.
