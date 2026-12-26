;; Copyright 2026 Anthropic PBC
;; SPDX-License-Identifier: Apache-2.0

;; A module written by hand that reads and changes the memory that a kept module of the tool left (step 2 of the
;; upgrades, `NOTES-upgrades-step-2.md`). It has the section, and its memory has the first size of a kept module's,
;; 64 pages, so an upgrade with `keep` hands it the memory of one, and hands its memory to one. It writes nothing
;; unless a method is called: it has no start function and no data. Its scratch is the 8 bytes at 0, which no module
;; of the tool uses.
;;
;; `record` replies the first 16 bytes of the record at 2097152. `tail` replies 8 bytes, the bitwise or of every
;; word from the end of the module area, which the record's word at 2097176 gives, up to the kept area: zeros when
;; the module before left nothing behind its own module area. `flip` takes an address of 8 bytes, low byte first,
;; and changes the lowest bit of the byte there. `grow` makes the memory one page larger.
(module
  (import "ic0" "msg_arg_data_size" (func $arg_size (result i64)))
  (import "ic0" "msg_arg_data_copy" (func $arg_copy (param i64 i64 i64)))
  (import "ic0" "msg_reply_data_append" (func $append (param i64 i64)))
  (import "ic0" "msg_reply" (func $reply))
  (memory i64 64)
  (func (export "canister_query record")
    (call $append (i64.const 2097152) (i64.const 16))
    (call $reply))
  (func (export "canister_query tail")
    (local $at i64)
    (local $all i64)
    (local.set $at (i64.add (i64.const 1114112) (i64.load (i64.const 2097176))))
    ;; Label 1 is the block, which the loop leaves, and label 0 the loop.
    (block
      (loop
        (br_if 1 (i64.ge_u (local.get $at) (i64.const 2097152)))
        (local.set $all (i64.or (local.get $all) (i64.load (local.get $at))))
        (local.set $at (i64.add (local.get $at) (i64.const 8)))
        (br 0)))
    (i64.store (i64.const 0) (local.get $all))
    (call $append (i64.const 0) (i64.const 8))
    (call $reply))
  (func (export "canister_update flip")
    (local $at i64)
    (if (i64.ne (call $arg_size) (i64.const 8))
      (then (unreachable)))
    (call $arg_copy (i64.const 0) (i64.const 0) (i64.const 8))
    (local.set $at (i64.load (i64.const 0)))
    (i64.store8 (local.get $at) (i64.xor (i64.load8_u (local.get $at)) (i64.const 1)))
    (call $reply))
  (func (export "canister_update grow")
    (drop (memory.grow (i64.const 1)))
    (call $reply))
  (@custom "icp:private enhanced-orthogonal-persistence" "")
)
