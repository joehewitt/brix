# Lane Types

### construction, sizes, reads, and string formatting

```brix
(import /core/lanes)

(main
  (let f4z (call F32x4))
  (let f4s (call F32x4 2.5f32))
  (let f4 (call F32x4 1.0f32 2.0f32 3.0f32 4.0f32))
  (let f2 (call F64x2 1.5 2.5))
  (let i4 (call I32x4 -1i32 2i32 -3i32 4i32))
  (let u4 (call U32x4 10u32 20u32 30u32 40u32))
  (let i2 (call I64x2 -100 200))
  (let u2 (call U64x2 1000u64 2000u64))
  (let m4 (call Mask32x4 true false true false))
  (let m2 (call Mask64x2 false true))
  (print (str (. F32x4 size) " " (. F64x2 size) " " (. I32x4 size) " " (. U32x4 size) " " (. I64x2 size) " " (. U64x2 size) " " (. Mask32x4 size) " " (. Mask64x2 size)))
  (print f4z)
  (print f4s)
  (print f4)
  (print f2)
  (print i4)
  (print u4)
  (print i2)
  (print u2)
  (print m4)
  (print m2)
  (print (str (. f4 x) " " (. f4 y) " " (. f4 z) " " (. f4 w) " " ([] f4 0) " " ([] f4 3)))
  (print (str (. f2 x) " " (. f2 y) " " ([] f2 0) " " ([] f2 1)))
  (print (str (. m4 x) " " (. m4 y) " " ([] m4 2) " " ([] m4 3) " " ([] m2 0) " " ([] m2 1)))
  (let d0 1.25f32)
  (let d1 2.25f32)
  (let d2 3.25f32)
  (let d3 4.25f32)
  (let dyn (call F32x4 d0 d1 d2 d3))
  (print (and (== (. dyn x) d0) (== (. dyn y) d1) (== (. dyn z) d2) (== (. dyn w) d3)))
  (let flag true)
  (let m4s (call Mask32x4 flag))
  (let m2s (call Mask64x2 (not flag)))
  (print (str m4s " " m2s))
)
```

```output
16 16 16 16 16 16 16 16
(0, 0, 0, 0)
(2.5, 2.5, 2.5, 2.5)
(1, 2, 3, 4)
(1.5, 2.5)
(-1, 2, -3, 4)
(10, 20, 30, 40)
(-100, 200)
(1000, 2000)
(true, false, true, false)
(false, true)
1 2 3 4 1 4
1.5 2.5 1.5 2.5
true false true false false true
true
(true, true, true, true) (false, false)
```

### arithmetic, scalar splats, negation, compound assignment, and equality

```brix
(import /core/lanes)

(main
  (let a (call F32x4 1.5f32 -2.0f32 4.0f32 8.5f32))
  (let b (call F32x4 0.5f32 4.0f32 -2.0f32 2.0f32))
  (let sum (+ a b))
  (let diff (- a b))
  (let prod (* a b))
  (let quot (/ a b))
  (let neg (- a))
  (let ok-f32
    (and
      (== (. sum x) (+ 1.5f32 0.5f32))
      (== (. sum y) (+ -2.0f32 4.0f32))
      (== (. sum z) (+ 4.0f32 -2.0f32))
      (== (. sum w) (+ 8.5f32 2.0f32))
      (== (. diff x) (- 1.5f32 0.5f32))
      (== (. diff w) (- 8.5f32 2.0f32))
      (== (. prod y) (* -2.0f32 4.0f32))
      (== (. prod z) (* 4.0f32 -2.0f32))
      (== (. quot x) (/ 1.5f32 0.5f32))
      (== (. quot w) (/ 8.5f32 2.0f32))
      (== (. neg y) 2.0f32)
      (== (. neg w) -8.5f32)
    )
  )
  (let splat-r (* (+ a 2.0f32) 0.5f32))
  (let splat-l (- 10.0f32 (/ 8.0f32 (call F32x4 1.0f32 2.0f32 4.0f32 8.0f32))))
  (let ok-splat
    (and
      (== splat-r (call F32x4 1.75f32 0.0f32 3.0f32 5.25f32))
      (== splat-l (call F32x4 2.0f32 6.0f32 8.0f32 9.0f32))
    )
  )
  (let acc (call F32x4 1.0f32 2.0f32 3.0f32 4.0f32))
  (+= acc 2.0f32)
  (*= acc (call F32x4 2.0f32 2.0f32 2.0f32 2.0f32))
  (-= acc 1.0f32)
  (/= acc 1.0f32)
  (let ok-assign (== acc (call F32x4 5.0f32 7.0f32 9.0f32 11.0f32)))

  (let d1 (call F64x2 3.0 -5.0))
  (let d2 (call F64x2 1.5 2.5))
  (let ok-f64
    (and
      (== (+ d1 d2) (call F64x2 4.5 -2.5))
      (== (- d1 d2) (call F64x2 1.5 -7.5))
      (== (* d1 d2) (call F64x2 4.5 -12.5))
      (== (/ d1 d2) (call F64x2 2.0 -2.0))
      (== (- d1) (call F64x2 -3.0 5.0))
    )
  )

  (let ia (call I32x4 -10i32 20i32 -30i32 40i32))
  (let ib (call I32x4 3i32 -4i32 5i32 8i32))
  (let ua (call U32x4 100u32 200u32 300u32 400u32))
  (let ub (call U32x4 7u32 8u32 9u32 10u32))
  (let i64a (call I64x2 -10000000000 30000000000))
  (let i64b (call I64x2 7 -3))
  (let u64a (call U64x2 50000000000u64 90000000000u64))
  (let u64b (call U64x2 5u64 9u64))
  (let ok-int
    (and
      (== (+ ia ib) (call I32x4 -7i32 16i32 -25i32 48i32))
      (== (- ia ib) (call I32x4 -13i32 24i32 -35i32 32i32))
      (== (* ia ib) (call I32x4 -30i32 -80i32 -150i32 320i32))
      (== (/ ia ib) (call I32x4 -3i32 -5i32 -6i32 5i32))
      (== (- ia) (call I32x4 10i32 -20i32 30i32 -40i32))
      (== (/ ua ub) (call U32x4 14u32 25u32 33u32 40u32))
      (== (* i64a i64b) (call I64x2 -70000000000 -90000000000))
      (== (/ i64a i64b) (call I64x2 (/ -10000000000 7) (/ 30000000000 -3)))
      (== (* u64a u64b) (call U64x2 250000000000u64 810000000000u64))
      (== (/ u64a u64b) (call U64x2 10000000000u64 10000000000u64))
    )
  )

  (let zero 0.0f32)
  (let nan (/ zero zero))
  (let vn (call F32x4 1.0f32 nan 3.0f32 4.0f32))
  (let ok-eq
    (and
      (== a a)
      (!= a b)
      (not (== vn vn))
      (!= vn vn)
      (== (call F64x2 1.0 2.0) (call F64x2 1.0 2.0))
      (!= (call F64x2 1.0 2.0) (call F64x2 1.0 3.0))
    )
  )
  (print (str ok-f32 " " ok-splat " " ok-assign " " ok-f64 " " ok-int " " ok-eq))
)
```

```output
true true true true true true
```

### integer bitwise, shifts, and mask logic

```brix
(import /core/lanes)

(main
  (let a (call U32x4 0x80000010 0x000000ff 0xf0f0f0f0 0x12345678))
  (let b (call U32x4 0x0f0f0f0f 0x00000f0f 0x0f0f0f0f 0x00ff00ff))
  (let a0 U32 0x80000010)
  (let a1 U32 0x000000ff)
  (let a2 U32 0xf0f0f0f0)
  (let a3 U32 0x12345678)
  (let b0 U32 0x0f0f0f0f)
  (let b1 U32 0x00000f0f)
  (let b2 U32 0x0f0f0f0f)
  (let b3 U32 0x00ff00ff)
  (let ok-bit32
    (and
      (== (/and/ a b) (call U32x4 (/and/ a0 b0) (/and/ a1 b1) (/and/ a2 b2) (/and/ a3 b3)))
      (== (/or/ a b) (call U32x4 (/or/ a0 b0) (/or/ a1 b1) (/or/ a2 b2) (/or/ a3 b3)))
      (== (/xor/ a b) (call U32x4 (/xor/ a0 b0) (/xor/ a1 b1) (/xor/ a2 b2) (/xor/ a3 b3)))
      (== (/and/ a 0xff) (call U32x4 0x10 0xff 0xf0 0x78))
      (== (not a) (call U32x4 (/not/ 0 a0) (/not/ 0 a1) (/not/ 0 a2) (/not/ 0 a3)))
      (== (/not/ 0 a) (not a))
    )
  )

  (let sh U32 4)
  (let shv (call U32x4 1u32 2u32 3u32 4u32))
  (let ok-shift32
    (and
      (== (/lshift/ a 4) (call U32x4 (/lshift/ a0 4) (/lshift/ a1 4) (/lshift/ a2 4) (/lshift/ a3 4)))
      (== (/rshift/ a 4) (call U32x4 (/rshift/ a0 4) (/rshift/ a1 4) (/rshift/ a2 4) (/rshift/ a3 4)))
      (== (/zrshift/ a 4) (call U32x4 (/zrshift/ a0 4) (/zrshift/ a1 4) (/zrshift/ a2 4) (/zrshift/ a3 4)))
      (== (/lshift/ a sh) (/lshift/ a 4))
      (== (/rshift/ a sh) (/rshift/ a 4))
      (== (/zrshift/ a sh) (/zrshift/ a 4))
      (== (/lshift/ a shv) (call U32x4 (/lshift/ a0 1) (/lshift/ a1 2) (/lshift/ a2 3) (/lshift/ a3 4)))
      (== (/rshift/ a shv) (call U32x4 (/rshift/ a0 1) (/rshift/ a1 2) (/rshift/ a2 3) (/rshift/ a3 4)))
      (== (/zrshift/ a shv) (call U32x4 (/zrshift/ a0 1) (/zrshift/ a1 2) (/zrshift/ a2 3) (/zrshift/ a3 4)))
      (== (/lshift/ a 0) a)
      (== (/rshift/ a 0) a)
      (== (/zrshift/ a 0) a)
    )
  )

  (let s64 (call I64x2 -16 64))
  (let sh64 I64 2)
  (let ok-shift64
    (and
      (== (/lshift/ s64 2) (call I64x2 (/lshift/ -16 2) (/lshift/ 64 2)))
      (== (/rshift/ s64 2) (call I64x2 (/rshift/ -16 2) (/rshift/ 64 2)))
      (== (/zrshift/ s64 2) (call I64x2 (/zrshift/ -16 2) (/zrshift/ 64 2)))
      (== (/rshift/ s64 sh64) (/rshift/ s64 2))
      (== (/zrshift/ s64 sh64) (/zrshift/ s64 2))
    )
  )

  (let m1 (call Mask32x4 true true false false))
  (let m2 (call Mask32x4 true false true false))
  (let ok-mask
    (and
      (== (/and/ m1 m2) (call Mask32x4 true false false false))
      (== (/or/ m1 m2) (call Mask32x4 true true true false))
      (== (/xor/ m1 m2) (call Mask32x4 false true true false))
      (== (not m1) (call Mask32x4 false false true true))
      (== (call (. m1 equal) m2) (call Mask32x4 true false false true))
      (== (call (. m1 not-equal) m2) (call Mask32x4 false true true false))
    )
  )
  (print (str ok-bit32 " " ok-shift32 " " ok-shift64 " " ok-mask))
)
```

```output
true true true true
```

### per-lane comparisons, mask properties, select, and reductions

```brix
(import /core/lanes)

(main
  (let a (call F32x4 1.0f32 5.0f32 3.0f32 4.0f32))
  (let b (call F32x4 2.0f32 5.0f32 1.0f32 8.0f32))
  (let lt (call (. a less) b))
  (let le (call (. a less-equal) b))
  (let gt (call (. a greater) b))
  (let ge (call (. a greater-equal) b))
  (let eq (call (. a equal) b))
  (let ne (call (. a not-equal) b))
  (let ok-fcmp
    (and
      (== lt (call Mask32x4 true false false true))
      (== le (call Mask32x4 true true false true))
      (== gt (call Mask32x4 false false true false))
      (== ge (call Mask32x4 false true true false))
      (== eq (call Mask32x4 false true false false))
      (== ne (call Mask32x4 true false true true))
      (== (call (. a less) 3.5f32) (call Mask32x4 true false true false))
      (== (call (. a greater-equal) 3.0f32) (call Mask32x4 false true true true))
    )
  )

  (let s (call I32x4 -5i32 0i32 7i32 -1i32))
  (let u (call U32x4 0xfffffffb 0 7 0xffffffff))
  (let ok-icmp
    (and
      (== (call (. s less) 0i32) (call Mask32x4 true false false true))
      (== (call (. u greater) 10u32) (call Mask32x4 true false false true))
      (== (call (. (call I64x2 -2 5) less) (call I64x2 0 5)) (call Mask64x2 true false))
      (== (call (. (call U64x2 10u64 20u64) less-equal) 10u64) (call Mask64x2 true false))
    )
  )

  (let none4 (call Mask32x4 false))
  (let all4 (call Mask32x4 true))
  (let none2 (call Mask64x2 false))
  (let one2 (call Mask64x2 true false))
  (let all2 (call Mask64x2 true))
  (let ok-mprops
    (and
      (not (. none4 any))
      (not (. none4 all))
      (== (. none4 count) 0)
      (. lt any)
      (not (. lt all))
      (== (. lt count) 2)
      (. all4 any)
      (. all4 all)
      (== (. all4 count) 4)
      (not (. none2 any))
      (not (. none2 all))
      (== (. none2 count) 0)
      (. one2 any)
      (not (. one2 all))
      (== (. one2 count) 1)
      (. all2 any)
      (. all2 all)
      (== (. all2 count) 2)
    )
  )

  (let sel-f (call select lt a b))
  (let sel-d (call select one2 (call F64x2 10.0 20.0) (call F64x2 30.0 40.0)))
  (let sel-i (call select lt (call I32x4 1i32 2i32 3i32 4i32) (call I32x4 9i32 8i32 7i32 6i32)))
  (let ok-select
    (and
      (== sel-f (call F32x4 1.0f32 5.0f32 1.0f32 4.0f32))
      (== sel-d (call F64x2 10.0 40.0))
      (== sel-i (call I32x4 1i32 8i32 7i32 4i32))
    )
  )

  (let ok-reduce
    (and
      (== (. a sum) (+ 1.0f32 5.0f32 3.0f32 4.0f32))
      (== (. a min) 1.0f32)
      (== (. a max) 5.0f32)
      (== (. (call F64x2 -3.5 9.25) sum) (+ -3.5 9.25))
      (== (. (call F64x2 -3.5 9.25) min) -3.5)
      (== (. (call F64x2 -3.5 9.25) max) 9.25)
      (== (. s sum) (+ -5i32 0i32 7i32 -1i32))
      (== (. s min) -5i32)
      (== (. s max) 7i32)
      (== (. (call U32x4 5u32 3000000000u32 2u32 10u32) min) 2u32)
      (== (. (call U32x4 5u32 3000000000u32 2u32 10u32) max) 3000000000u32)
      (== (. (call I64x2 -100 250) sum) 150)
      (== (. (call I64x2 -100 250) min) -100)
      (== (. (call I64x2 -100 250) max) 250)
      (== (. (call U64x2 5u64 1000000000000u64) sum) 1000000000005u64)
      (== (. (call U64x2 5u64 1000000000000u64) min) 5u64)
      (== (. (call U64x2 5u64 1000000000000u64) max) 1000000000000u64)
    )
  )
  (print (str ok-fcmp " " ok-icmp " " ok-mprops " " ok-select " " ok-reduce))
)
```

```output
true true true true true
```

### shuffles, conversions, bits (lanes and scalars), and float intrinsics

```brix
(import /core/lanes)
(import /core/intrinsics)

(main
  (let v (call F32x4 10.0f32 20.0f32 30.0f32 40.0f32))
  (let d (call F64x2 7.0 9.0))
  (let ok-shuffle
    (and
      (== (call (. v shuffle) 0 1 2 3) v)
      (== (call (. v shuffle) 2 2 2 2) (call F32x4 30.0f32))
      (== (call (. v shuffle) 1 2 3 0) (call F32x4 20.0f32 30.0f32 40.0f32 10.0f32))
      (== (call (. v shuffle) 2 3 0 1) (call F32x4 30.0f32 40.0f32 10.0f32 20.0f32))
      (== (call (. v shuffle) 3 0 1 2) (call F32x4 40.0f32 10.0f32 20.0f32 30.0f32))
      (== (call (. v shuffle) 0 0 1 1) (call F32x4 10.0f32 10.0f32 20.0f32 20.0f32))
      (== (call (. v shuffle) 2 2 3 3) (call F32x4 30.0f32 30.0f32 40.0f32 40.0f32))
      (== (call (. v shuffle) 0 2 0 2) (call F32x4 10.0f32 30.0f32 10.0f32 30.0f32))
      (== (call (. v shuffle) 1 3 1 3) (call F32x4 20.0f32 40.0f32 20.0f32 40.0f32))
      (== (call (. v shuffle) 2 0 1 3) (call F32x4 30.0f32 10.0f32 20.0f32 40.0f32))
      (== (call (. v shuffle) 3 2 1 0) (call F32x4 40.0f32 30.0f32 20.0f32 10.0f32))
      (== (call (. d shuffle) 0 1) d)
      (== (call (. d shuffle) 1 0) (call F64x2 9.0 7.0))
      (== (call (. d shuffle) 1 1) (call F64x2 9.0 9.0))
    )
  )

  (let f4 (call F32x4 -3.7f32 0.0f32 2.9f32 15.2f32))
  (let i4 (as f4 I32x4))
  (let u4 (as (call F32x4 0.0f32 1.9f32 42.5f32 100.0f32) U32x4))
  (let d2 (call F64x2 -8.9 12.7))
  (let i2 (as d2 I64x2))
  (let ok-cast
    (and
      (== i4 (call I32x4 -3i32 0i32 2i32 15i32))
      (== (as i4 F32x4) (call F32x4 -3.0f32 0.0f32 2.0f32 15.0f32))
      (== u4 (call U32x4 0u32 1u32 42u32 100u32))
      (== (as u4 F32x4) (call F32x4 0.0f32 1.0f32 42.0f32 100.0f32))
      (== i2 (call I64x2 -8 12))
      (== (as i2 F64x2) (call F64x2 -8.0 12.0))
      (== (as (call U64x2 5u64 9u64) F64x2) (call F64x2 5.0 9.0))
    )
  )

  (let bf (call F32x4 1.0f32 -2.0f32 0.0f32 0.5f32))
  (let bu (call (of bits U32x4) bf))
  (let bm (call (of bits Mask32x4) (call U32x4 0xffffffff 0 0xffffffff 0)))
  (let ok-lane-bits
    (and
      (== bu (call U32x4 0x3f800000 0xc0000000 0 0x3f000000))
      (== (call (of bits F32x4) bu) bf)
      (== bm (call Mask32x4 true false true false))
      (== (call (of bits U32x4) bm) (call U32x4 0xffffffff 0 0xffffffff 0))
      (== (call (of bits U64x2) (call F64x2 1.0 -2.0)) (call U64x2 0x3ff0000000000000 0xc000000000000000))
    )
  )

  (let sf 1.0f32)
  (let sfn -0.0f32)
  (let sd -2.0)
  (let one-bits U32 0x3f800000)
  (let one-bits-i I32 (as 0x3f800000 I32))
  (let neg-zero-bits U32 0x80000000)
  (let neg-two-d U64 0xc000000000000000)
  (let one-d U64 0x3ff0000000000000)
  (let ok-scalar-bits
    (and
      (== (call (of bits U32) sf) one-bits)
      (== (call (of bits I32) sf) one-bits-i)
      (== (call (of bits F32) one-bits) 1.0f32)
      (== (call (of bits F32) -1073741824i32) -2.0f32)
      (== (call (of bits U32) sfn) neg-zero-bits)
      (== (call (of bits U64) sd) neg-two-d)
      (== (call (of bits F64) one-d) 1.0)
      (== (call (of bits F64) (call (of bits I64) sd)) sd)
    )
  )

  (let x4 (call F32x4 4.0f32 9.0f32 16.0f32 25.0f32))
  (let r4 (call F32x4 -1.6f32 -1.2f32 1.2f32 1.6f32))
  (let x2 (call F64x2 4.0 9.0))
  (let r2 (call F64x2 -1.6 1.6))
  (let ok-intrinsics
    (and
      (== (call sqrt x4) (call F32x4 (call sqrt 4.0f32) (call sqrt 9.0f32) (call sqrt 16.0f32) (call sqrt 25.0f32)))
      (== (call abs r4) (call F32x4 (call abs -1.6f32) (call abs -1.2f32) (call abs 1.2f32) (call abs 1.6f32)))
      (== (call min r4 (call F32x4 0.0f32)) (call F32x4 -1.6f32 -1.2f32 0.0f32 0.0f32))
      (== (call max r4 (call F32x4 0.0f32)) (call F32x4 0.0f32 0.0f32 1.2f32 1.6f32))
      (== (call floor r4) (call F32x4 (call floor -1.6f32) (call floor -1.2f32) (call floor 1.2f32) (call floor 1.6f32)))
      (== (call ceil r4) (call F32x4 (call ceil -1.6f32) (call ceil -1.2f32) (call ceil 1.2f32) (call ceil 1.6f32)))
      (== (call round r4) (call F32x4 (call round -1.6f32) (call round -1.2f32) (call round 1.2f32) (call round 1.6f32)))
      (== (call trunc r4) (call F32x4 (call trunc -1.6f32) (call trunc -1.2f32) (call trunc 1.2f32) (call trunc 1.6f32)))
      (== (call fma (call F32x4 2.0f32 3.0f32 4.0f32 5.0f32) (call F32x4 10.0f32) (call F32x4 1.0f32 2.0f32 3.0f32 4.0f32)) (call F32x4 21.0f32 32.0f32 43.0f32 54.0f32))
      (== (call sqrt x2) (call F64x2 2.0 3.0))
      (== (call abs r2) (call F64x2 1.6 1.6))
      (== (call floor r2) (call F64x2 -2.0 1.0))
      (== (call ceil r2) (call F64x2 -1.0 2.0))
      (== (call round r2) (call F64x2 -2.0 2.0))
      (== (call trunc r2) (call F64x2 -1.0 1.0))
      (== (call fma x2 (call F64x2 2.0 3.0) (call F64x2 1.0 -1.0)) (call F64x2 9.0 26.0))
    )
  )
  (print (str ok-shuffle " " ok-cast " " ok-lane-bits " " ok-scalar-bits " " ok-intrinsics))
)
```

```output
true true true true true
```

### array views, structs, tables, calls, and more than eight lane arguments

```brix
(import /core/lanes)
(import /core/intrinsics)
(import /core/table)

(type + Mat4 (is Tuple)
  (prop + c0 F32x4)
  (prop + c1 F32x4)
  (prop + c2 F32x4)
  (prop + c3 F32x4)
)

(type + FiveLanes (is Tuple)
  (prop + v0 F32x4)
  (prop + v1 F32x4)
  (prop + v2 F32x4)
  (prop + v3 F32x4)
  (prop + v4 F32x4)
)

(type + Particle (is Struct)
  (prop + pos F32x4)
  (prop + vel F32x4)
  (prop + id I32)
)

(fn-expr + mat-mul Mat4
  (param a Mat4)
  (param b Mat4)
  (call Mat4
    (call mul-col a (. b c0))
    (call mul-col a (. b c1))
    (call mul-col a (. b c2))
    (call mul-col a (. b c3))
  )
)

(fn-expr + mul-col F32x4
  (param a Mat4)
  (param col F32x4)
  (call fma (. a c3) (call F32x4 (. col w))
    (call fma (. a c2) (call F32x4 (. col z))
      (call fma (. a c1) (call F32x4 (. col y))
        (* (. a c0) (. col x))
      )
    )
  )
)

(fn-expr + sum-five F32x4
  (param x FiveLanes)
  (+ (. x v0) (. x v1) (. x v2) (. x v3) (. x v4))
)

(fn-expr + sum-twelve F32x4
  (param a0 F32x4)
  (param a1 F32x4)
  (param a2 F32x4)
  (param a3 F32x4)
  (param a4 F32x4)
  (param a5 F32x4)
  (param a6 F32x4)
  (param a7 F32x4)
  (param a8 F32x4)
  (param a9 F32x4)
  (param a10 F32x4)
  (param a11 F32x4)
  (+ a0 a1 a2 a3 a4 a5 a6 a7 a8 a9 a10 a11)
)

(fn-do + try-bad-view (of Array F32x4) (?! Error)
  (let bad (call (of Array F32) 5))
  (return (as bad (of Array F32x4)))
)

(fn-do + bad-view String
  (let outcome (catch (call try-bad-view)))
  (match outcome
    (case (: err Error)
      (return (. err message))
    )
    (default
      (return "no-error")
    )
  )
)

(main
  (let raw (call (of Array F32) 8))
  (for (in i (..< 0 8))
    (= ([] raw i) (as (+ i 1) F32))
  )
  (let view (as raw (of Array F32x4)))
  (let ok-view-read (and (== (. view length) 2) (== ([] view 0) (call F32x4 1.0f32 2.0f32 3.0f32 4.0f32)) (== ([] view 1) (call F32x4 5.0f32 6.0f32 7.0f32 8.0f32))))
  (= ([] view 0) (* ([] view 0) 2.0f32))
  (let ok-view-alias (and (== ([] raw 0) 2.0f32) (== ([] raw 3) 8.0f32)))
  (let imm (. raw immutable))
  (let imm-view (as imm (of ImmutableArray F32x4)))
  (let ok-imm-view (and (== (. imm-view length) 2) (== ([] imm-view 0) (call F32x4 2.0f32 4.0f32 6.0f32 8.0f32))))
  (let raw-d (call (of Array F64) 4))
  (= ([] raw-d 0) 1.5)
  (= ([] raw-d 1) 2.5)
  (= ([] raw-d 2) 3.5)
  (= ([] raw-d 3) 4.5)
  (let view-d (as raw-d (of Array F64x2)))
  (let imm-d (as (. raw-d immutable) (of ImmutableArray F64x2)))
  (let raw-i32 (call (of Array I32) 4))
  (= ([] raw-i32 0) -1i32)
  (= ([] raw-i32 1) 2i32)
  (= ([] raw-i32 2) -3i32)
  (= ([] raw-i32 3) 4i32)
  (let view-i32 (as raw-i32 (of Array I32x4)))
  (let imm-i32 (as (. raw-i32 immutable) (of ImmutableArray I32x4)))
  (let raw-u32 (call (of Array U32) 4))
  (= ([] raw-u32 0) 10u32)
  (= ([] raw-u32 1) 20u32)
  (= ([] raw-u32 2) 30u32)
  (= ([] raw-u32 3) 40u32)
  (let view-u32 (as raw-u32 (of Array U32x4)))
  (let imm-u32 (as (. raw-u32 immutable) (of ImmutableArray U32x4)))
  (let raw-i64 (call (of Array I64) 2))
  (= ([] raw-i64 0) -10)
  (= ([] raw-i64 1) 20)
  (let view-i64 (as raw-i64 (of Array I64x2)))
  (let imm-i64 (as (. raw-i64 immutable) (of ImmutableArray I64x2)))
  (let raw-u64 (call (of Array U64) 2))
  (= ([] raw-u64 0) 100u64)
  (= ([] raw-u64 1) 200u64)
  (let view-u64 (as raw-u64 (of Array U64x2)))
  (let imm-u64 (as (. raw-u64 immutable) (of ImmutableArray U64x2)))
  (let ok-all-views
    (and
      (== ([] view-d 1) (call F64x2 3.5 4.5))
      (== ([] imm-d 0) (call F64x2 1.5 2.5))
      (== ([] view-i32 0) (call I32x4 -1i32 2i32 -3i32 4i32))
      (== ([] imm-i32 0) ([] view-i32 0))
      (== ([] view-u32 0) (call U32x4 10u32 20u32 30u32 40u32))
      (== ([] imm-u32 0) ([] view-u32 0))
      (== ([] view-i64 0) (call I64x2 -10 20))
      (== ([] imm-i64 0) ([] view-i64 0))
      (== ([] view-u64 0) (call U64x2 100u64 200u64))
      (== ([] imm-u64 0) ([] view-u64 0))
    )
  )
  (let err-msg (call bad-view))
  (print err-msg)

  (let id (call Mat4
    (call F32x4 1.0f32 0.0f32 0.0f32 0.0f32)
    (call F32x4 0.0f32 1.0f32 0.0f32 0.0f32)
    (call F32x4 0.0f32 0.0f32 1.0f32 0.0f32)
    (call F32x4 0.0f32 0.0f32 0.0f32 1.0f32)
  ))
  (let tr (call Mat4
    (call F32x4 2.0f32 0.0f32 0.0f32 0.0f32)
    (call F32x4 0.0f32 3.0f32 0.0f32 0.0f32)
    (call F32x4 0.0f32 0.0f32 4.0f32 0.0f32)
    (call F32x4 10.0f32 20.0f32 30.0f32 1.0f32)
  ))
  (let prod (call mat-mul id tr))
  (let ok-hva (== prod tr))

  (let five (call FiveLanes (call F32x4 1.0f32) (call F32x4 2.0f32) (call F32x4 3.0f32) (call F32x4 4.0f32) (call F32x4 5.0f32)))
  (let ok-large (== (call sum-five five) (call F32x4 15.0f32)))

  (let total12
    (call sum-twelve
      (call F32x4 1.0f32)
      (call F32x4 2.0f32)
      (call F32x4 3.0f32)
      (call F32x4 4.0f32)
      (call F32x4 5.0f32)
      (call F32x4 6.0f32)
      (call F32x4 7.0f32)
      (call F32x4 8.0f32)
      (call F32x4 9.0f32)
      (call F32x4 10.0f32)
      (call F32x4 11.0f32)
      (call F32x4 12.0f32)
    )
  )
  (let ok-twelve (== total12 (call F32x4 78.0f32)))

  (let tbl (call (of Table Particle) 2))
  (= (. ([] tbl 0) pos) (call F32x4 1.0f32 2.0f32 3.0f32 4.0f32))
  (= (. ([] tbl 0) vel) (call F32x4 0.5f32 0.5f32 0.5f32 0.5f32))
  (= (. ([] tbl 0) id) 10i32)
  (= (. ([] tbl 1) pos) (call F32x4 5.0f32 6.0f32 7.0f32 8.0f32))
  (= (. ([] tbl 1) vel) (call F32x4 1.0f32 2.0f32 3.0f32 4.0f32))
  (= (. ([] tbl 1) id) 20i32)
  (let pos-col (. tbl pos))
  (let vel-col (. tbl vel))
  (let ok-table
    (and
      (== (+ ([] pos-col 0) ([] vel-col 0)) (call F32x4 1.5f32 2.5f32 3.5f32 4.5f32))
      (== (+ (. ([] tbl 1) pos) (. ([] tbl 1) vel)) (call F32x4 6.0f32 8.0f32 10.0f32 12.0f32))
      (== (. ([] tbl 1) id) 20i32)
    )
  )

  (print (str ok-view-read " " ok-view-alias " " ok-imm-view " " ok-all-views " " ok-hva " " ok-large " " ok-twelve " " ok-table))
)
```

```output
Cannot view an array of length 5 as F32x4: length must be a multiple of 4; slice to whole lanes first (remainders belong to for-all)
true true true true true true true true
```

### Multi-lane construction keeps prior lanes live while materializing later lane operands.

```brix
(import /core/lanes)

(type + FourCols (is Tuple)
  (prop + c0 F32x4)
  (prop + c1 F32x4)
  (prop + c2 F32x4)
  (prop + c3 F32x4)
)

(fn-do + bump F32
  (param x F32)
  (return (+ x 1.0f32))
)

(fn-do + build-mixed FourCols
  (param a F32)
  (param b F32)
  (let x (call bump a))
  (let y (call bump b))
  (return
    (call FourCols
      (call F32x4 x 0.0f32 0.0f32 0.0f32)
      (call F32x4 0.0f32 y 0.0f32 0.0f32)
      (call F32x4 0.0f32 0.0f32 (+ x y) -1.0f32)
      (call F32x4 (call bump y) 2.0f32 (* x y) 4.0f32)
    )
  )
)

(main
  (let m (call build-mixed 2.0f32 3.0f32))
  (print (str (. m c0) " " (. m c1) " " (. m c2) " " (. m c3)))
)
```

```output
(3, 0, 0, 0) (0, 4, 0, 0) (0, 0, 7, -1) (5, 2, 12, 4)
```

### Named arguments given out of order reach their own lanes and are evaluated as written.

```brix
(import /core/intrinsics)
(import /core/lanes)

(fn-do + note F32
  (param name String)
  (param value F32)
  (print name)
  (return value)
)

(main
  (let v (call F32x4 (:w (call note "w" 4.0f32)) (:x (call note "x" 1.0f32)) (:z 3.0f32) (:y 2.0f32)))
  (print v)
  (print (call (. v shuffle) (:i3 0) (:i2 1) (:i1 2) (:i0 3)))
  (print (call select (:when-false v) (:when-true (call F32x4 0.0f32)) (:mask (call (. v greater) 2.0f32))))
  (print (call fma (:c 1.0) (:b 3.0) (:a 2.0)))
)
```

```output
w
x
(1, 2, 3, 4)
(4, 3, 2, 1)
(1, 2, 0, 0)
7
```

### A mask read from raw bits is true in every lane with a bit set, however it is used.

```brix
(import /core/lanes)

(main
  (let bits32 (call U32x4 0u32 1u32 0x80000000u32 0xffffffffu32))
  (let m (call (of bits Mask32x4) bits32))
  (print (str m " " (. m any) " " (. m all) " " (. m count)))
  (print (call select m (call U32x4 8u32) (call U32x4 0u32)))
  (print (call (of bits U32x4) m))
  (print (call (. m equal) (call (. bits32 not-equal) 0u32)))
  (let n (call (of bits Mask64x2) (call U64x2 0x100000000u64 0u64)))
  (print (str n " " (. n any) " " (. n all) " " (. n count)))
  (print (call select n (call U64x2 8u64) (call U64x2 0u64)))
)
```

```output
(false, true, true, true) true false 3
(0, 8, 8, 8)
(0, 4294967295, 4294967295, 4294967295)
(true, true, true, true)
(true, false) true false 1
(8, 0)
```
