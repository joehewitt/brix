# Lane types

Lane types hold a fixed number of scalar lanes in a single 16-byte SIMD value. They live in
`/core/lanes` and must be imported with `(import /core/lanes)`{.brix}.

All eight lane types have size 16 bytes and alignment 16 bytes. They are immutable values, like
tuples, and carry no units.

## Types

| Type | Lanes | Element type | Kind |
| --- | --- | --- | --- |
| `F32x4` | 4 | `F32` | Floating-point |
| `F64x2` | 2 | `F64` | Floating-point |
| `I32x4` | 4 | `I32` | Signed integer |
| `U32x4` | 4 | `U32` | Unsigned integer |
| `I64x2` | 2 | `I64` | Signed integer |
| `U64x2` | 2 | `U64` | Unsigned integer |
| `Mask32x4` | 4 | `Bool` | 32-bit lane mask |
| `Mask64x2` | 2 | `Bool` | 64-bit lane mask |

## Construction and lane reads

Every lane type has three constructors:

- With no arguments, `(call F32x4)`{.brix} makes a zeroed value (or all-`false` for masks).
- With one scalar argument, `(call F32x4 0.5f32)`{.brix} splats that scalar into every lane.
- With one argument per lane, `(call F32x4 1.0f32 2.0f32 3.0f32 4.0f32)`{.brix} sets each lane.

Read individual lanes with `x`, `y`, `z` and `w` (or `x` and `y` on 2-lane types), or with
`([] v k)`{.brix} where `k` is a compile-time constant integer in range. Because lane values are
immutable, assigning to a lane by index is a compile-time error. Converting a lane value to
`String` prints its lanes in tuple style, such as `(1, 2, 3, 4)`.

```brix
(import /core/lanes)

(main
  (let zero (call F32x4))
  (let half (call F32x4 0.5f32))
  (let v (call F32x4 1.0f32 2.0f32 3.0f32 4.0f32))
  (let m (call Mask32x4 true false true false))
  (print zero)
  (print half)
  (print (str (. v x) " " (. v y) " " ([] v 2) " " ([] v 3)))
  (print (str (. m x) " " ([] m 1) " " m))
)
```

```output
(0, 0, 0, 0)
(0.5, 0.5, 0.5, 0.5)
1 2 3 4
true false (true, false, true, false)
```

## Operators

Numeric lane types support per-lane `+`, `-`, `*`, `/` and prefix `-`, as well as compound
assignments `+=`, `-=`, `*=` and `/=`. When one operand of a binary arithmetic operator is a
scalar of the element type, it splats across every lane.

Integer lane types also support per-lane `/and/`, `/or/`, `/xor/`, `not`, `/lshift/`, `/rshift/`
(arithmetic right shift) and `/zrshift/` (logical right shift). Bitwise binary operators accept a
scalar operand on either side; shifts accept a lane vector or a scalar shift count on the right.

Masks support `/and/`, `/or/`, `/xor/` and `not`.

`==` and `!=` compare two values of the same lane type and return a single `Bool` (`true` for `==`
only when every lane is equal). Ordering operators (`<`, `<=`, `>`, `>=`) are compile-time errors
on lane types; use the per-lane comparison methods instead.

```brix
(import /core/lanes)

(main
  (let a (call F32x4 1.0f32 2.0f32 3.0f32 4.0f32))
  (let b (call F32x4 10.0f32 20.0f32 30.0f32 40.0f32))
  (print (+ (* a 2.0f32) b))
  (print (- a))
  (let bits-v (call U32x4 0x0f 0xf0 0xff 0x00))
  (print (/lshift/ (/and/ bits-v 0x0f) 4))
  (print (== a (call F32x4 1.0f32 2.0f32 3.0f32 4.0f32)))
  (print (!= a b))
)
```

```output
(12, 24, 36, 48)
(-1, -2, -3, -4)
(240, 0, 240, 0)
true
true
```

## Per-lane comparisons, masks and `select`

Numeric lane types provide six comparison methods: `equal`, `not-equal`, `less`, `less-equal`,
`greater` and `greater-equal`. Each accepts either another value of the same lane type or a
splatted scalar on the right, and returns `Mask32x4` (for 4-lane types) or `Mask64x2` (for 2-lane
types). Masks provide `equal` and `not-equal`.

A mask lane is either `true` or `false`. In raw bits, a `true` lane has every bit set and a `false`
lane has none.

Masks expose three read-only properties:

- `any`: `Bool`, `true` if at least one lane is `true`.
- `all`: `Bool`, `true` if every lane is `true`.
- `count`: `Size`, the number of `true` lanes.

`(call select mask when-true when-false)`{.brix} chooses each lane from `when-true` where `mask`
is `true`, and from `when-false` where `mask` is `false`. The mask and values must have matching
lane widths (32-bit or 64-bit).

```brix
(import /core/lanes)

(main
  (let a (call F32x4 1.0f32 6.0f32 3.0f32 8.0f32))
  (let m (call (. a greater) 4.0f32))
  (print m)
  (print (str (. m any) " " (. m all) " " (. m count)))
  (print (call select m (call F32x4 100.0f32) a))
)
```

```output
(false, true, false, true)
true false 2
(1, 100, 3, 100)
```

## Reductions and shuffles

Numeric lane types expose horizontal reduction properties:

- `(. v sum)`: sum of all lanes.
- `(. v min)`: minimum lane.
- `(. v max)`: maximum lane.

`(call (. v shuffle) i0 i1 i2 i3)`{.brix} (or `(call (. v shuffle) i0 i1)`{.brix} on 2-lane types)
reorders or duplicates lanes using compile-time constant lane indices.

```brix
(import /core/lanes)

(main
  (let v (call F32x4 3.0f32 1.0f32 4.0f32 2.0f32))
  (print (str (. v sum) " " (. v min) " " (. v max)))
  (print (call (. v shuffle) 2 0 1 3))
  (print (call (. (call F64x2 7.0 9.0) shuffle) 1 0))
)
```

```output
10 1 4
(4, 3, 1, 2)
(9, 7)
```

## Conversions and `bits`

`(as v Target)`{.brix} converts lane by lane between numeric lane types of the same lane count
(`F32x4`, `I32x4` and `U32x4`; or `F64x2`, `I64x2` and `U64x2`). Casting across different lane
counts is a compile-time error.

`(call (of bits Target) v)`{.brix} reinterprets raw bits without numeric conversion. It works
between any two 16-byte lane types (including masks), and between matching-width scalar numeric
types: `F32`, `I32` and `U32`, or `F64`, `I64` and `U64`.

A lane of bits read as a mask is `true` if any of its bits is set, and `false` if none is. So
`(call (of bits Mask32x4) v)`{.brix} gives the same answers however the mask is used after, and
reading a `true` lane back as bits gives every bit set, not the bits it was made from.

```brix
(import /core/lanes)

(main
  (let f (call F32x4 -2.7f32 0.0f32 1.5f32 4.9f32))
  (let i (as f I32x4))
  (print i)
  (print (as i F32x4))
  (let raw-lane (call (of bits U32x4) (call F32x4 1.0f32 -2.0f32 0.0f32 0.5f32)))
  (print (call (of bits F32x4) raw-lane))
  (let raw-f32 (call (of bits U32) 1.0f32))
  (print (str raw-f32 " " (call (of bits F32) raw-f32)))
  (let flags (call (of bits Mask32x4) (call U32x4 0u32 1u32 0x80000000u32 0u32)))
  (print (str flags " " (. flags count)))
)
```

```output
(-2, 0, 1, 4)
(-2, 0, 1, 4)
(1, -2, 0, 0.5)
1065353216 1
(false, true, true, false) 2
```

## Float intrinsics

Importing `/core/intrinsics` provides lane overloads of `sqrt`, `abs`, `min`, `max`, `floor`,
`ceil`, `round`, `trunc` and `fma` for `F32x4` and `F64x2`.

```brix
(import /core/lanes)
(import /core/intrinsics)

(main
  (let v (call F32x4 4.0f32 9.0f32 16.0f32 25.0f32))
  (print (call sqrt v))
  (print (call fma v (call F32x4 2.0f32) (call F32x4 1.0f32)))
  (print (call floor (call F32x4 -1.2f32 1.8f32 -0.5f32 3.0f32)))
)
```

```output
(2, 3, 4, 5)
(9, 19, 33, 51)
(-2, 1, -1, 3)
```

## Array views

An `Array` or `ImmutableArray` of `F32`, `F64`, `I32`, `U32`, `I64` or `U64` can be viewed as an
array of the matching lane type (`F32x4`, `F64x2`, `I32x4`, `U32x4`, `I64x2` or `U64x2`) with
`as`. The view shares the same backing storage.

If the array's length is not a multiple of the lane count, the conversion raises an `Error` rather
than truncating or panicking. Slice the array to whole lanes first.

```brix
(import /core/lanes)

(main
  (let raw (call (of Array F32) 8))
  (for (in i (..< 0 8))
    (= ([] raw i) (as (+ i 1) F32))
  )
  (let lanes (as raw (of Array F32x4)))
  (= ([] lanes 0) (* ([] lanes 0) 10.0f32))
  (print ([] lanes 0))
  (print ([] lanes 1))
  (print ([] raw 2))
)
```

```output
(10, 20, 30, 40)
(5, 6, 7, 8)
30
```
