;; Copyright 2026 Anthropic PBC
;; SPDX-License-Identifier: Apache-2.0

;; The module of `encoded.rt`, as text. `check.sh` checks that `wasm-tools parse` gives the bytes that the encoder
;; writes, so the two have to change together.
(module
  (type (func (result i32)))
  (type (func))
  (func (type 0)
    i64.const 1114120
    i32.load8_u
    i64.const 1114121
    i32.load8_u
    i64.const 1114112
    i32.load8_u
    i32.add
    i32.add)
  (func (type 1)
    i64.const 1114120
    i32.const 1
    i32.const 2
    memory.init 0)
  (memory i64 18)
  (global (mut i64) (i64.const 1114112))
  (export "main" (func 0))
  (export "memory" (memory 0))
  (start 1)
  (data "\07\2a\05\09")
  (@custom "icp:private enhanced-orthogonal-persistence" "")
  (@custom "note" "\01\02\03"))
