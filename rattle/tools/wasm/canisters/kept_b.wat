;; Copyright 2026 Anthropic PBC
;; SPDX-License-Identifier: Apache-2.0

;; `kept.wat` with another letter and a start function, written by hand (step 0 of the upgrades). An upgrade from one
;; to the other changes the module and, with `keep`, not the memory.
;;
;; The start function looks at the memory that it finds, as a module that keeps its memory has to: it traps when the
;; counter is 13, which refuses the upgrade, and otherwise counts its run in the byte at 1114370. A global, which
;; every new instance starts from 0, says that it ran: `canister_post_upgrade` traps unless it ran first.
(module
  (import "ic0" "msg_arg_data_size" (func $arg_size (result i64)))
  (import "ic0" "msg_reply_data_append" (func $append (param i64 i64)))
  (import "ic0" "msg_reply" (func $reply))
  (import "ic0" "trap" (func $trap (param i64 i64)))
  (memory (export "memory") i64 18)
  (global $started (mut i32) (i32.const 0))
  ;; The module's letter, then three texts to trap with, of 27, 24 and 41 bytes.
  (data $texts "bpost_upgrade: asked to trapstart: the counter is 13post_upgrade: no start function ran first")
  (func $count (param $at i64)
    (i64.store8 (local.get $at) (i64.add (i64.load8_u (local.get $at)) (i64.const 1))))
  (func $start
    (if (i64.eq (i64.load (i64.const 1114120)) (i64.const 13))
      (then
        (memory.init $texts (i64.const 1114384) (i32.const 28) (i32.const 24))
        (call $trap (i64.const 1114384) (i64.const 24))))
    (call $count (i64.const 1114370))
    (global.set $started (i32.const 1)))
  (start $start)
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
  ;; It traps unless the start function ran in this instance, and with an argument, after it has counted its run.
  (func (export "canister_post_upgrade")
    (if (i32.eqz (global.get $started))
      (then
        (memory.init $texts (i64.const 1114384) (i32.const 52) (i32.const 41))
        (call $trap (i64.const 1114384) (i64.const 41))))
    (call $count (i64.const 1114369))
    (if (i64.ne (call $arg_size) (i64.const 0))
      (then
        (memory.init $texts (i64.const 1114384) (i32.const 1) (i32.const 27))
        (call $trap (i64.const 1114384) (i64.const 27)))))
  (@custom "icp:private enhanced-orthogonal-persistence" "")
)
