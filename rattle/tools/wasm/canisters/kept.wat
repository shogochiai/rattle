;; Copyright 2026 Anthropic PBC
;; SPDX-License-Identifier: Apache-2.0

;; A module that keeps its memory across an upgrade, written by hand (step 0 of the upgrades). It has the custom
;; section that the Internet Computer asks for before it hands a canister's memory to a new module. The cases of
;; `cases.txt` use it and `kept_b.wat` to test the runner's `keep`, `replace` and `status`.
;;
;; The counter of 8 bytes is at 1114120, where `handmade.wat` has its own. Three counts of one byte each are at
;; 1114368: the runs of `canister_pre_upgrade`, of `canister_post_upgrade` and of a start function, which this module
;; doesn't have. The texts are a passive data segment, which nothing places: a method copies what it replies or
;; traps with to 1114384. No method needs an active segment or a global to find the state.
(module
  (import "ic0" "msg_arg_data_size" (func $arg_size (result i64)))
  (import "ic0" "msg_reply_data_append" (func $append (param i64 i64)))
  (import "ic0" "msg_reply" (func $reply))
  (import "ic0" "trap" (func $trap (param i64 i64)))
  (memory (export "memory") i64 18)
  ;; The module's letter, then the text of 27 bytes that `canister_post_upgrade` traps with.
  (data $texts "apost_upgrade: asked to trap")
  (func $count (param $at i64)
    (i64.store8 (local.get $at) (i64.add (i64.load8_u (local.get $at)) (i64.const 1))))
  (func (export "canister_init")
    (i64.store (i64.const 1114120) (i64.const 10)))
  (func (export "canister_update inc")
    (i64.store (i64.const 1114120) (i64.add (i64.load (i64.const 1114120)) (i64.const 1)))
    (call $append (i64.const 1114120) (i64.const 8))
    (call $reply))
  (func (export "canister_query get")
    (call $append (i64.const 1114120) (i64.const 8))
    (call $reply))
  (func (export "canister_query hooks")
    (call $append (i64.const 1114368) (i64.const 3))
    (call $reply))
  (func (export "canister_query version")
    (memory.init $texts (i64.const 1114384) (i32.const 0) (i32.const 1))
    (call $append (i64.const 1114384) (i64.const 1))
    (call $reply))
  (func (export "canister_pre_upgrade")
    (call $count (i64.const 1114368)))
  ;; With an argument it traps, after it has counted its run.
  (func (export "canister_post_upgrade")
    (call $count (i64.const 1114369))
    (if (i64.ne (call $arg_size) (i64.const 0))
      (then
        (memory.init $texts (i64.const 1114384) (i32.const 1) (i32.const 27))
        (call $trap (i64.const 1114384) (i64.const 27)))))
  (@custom "icp:private enhanced-orthogonal-persistence" "")
)
