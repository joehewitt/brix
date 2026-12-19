# For-all widening analysis reports

### Clean saxpy produces no widening warning

```brix warn
(import /core)

(fn-do _ saxpy _
  (param x (of Array F32))
  (param y (of Array F32))
  (param scale F32)
  (for-all (in index (..< 0 (. y length)))
    (= ([] y index) (+ ([] y index) (* scale ([] x index))))
  )
)

(main
  (let x (call (of Array F32) 4))
  (let y (call (of Array F32) 4))
  (for (in i (..< 0 4))
    (= ([] x i) (as (+ i 1) F32))
    (= ([] y i) 10.0f32)
  )
  (call saxpy x y 2.0f32)
  (print ([] y 3))
)
```

```stderr
```

```output
18
```

### Struct value splits cleanly with no widening warning

```brix warn
(import /core)

(type + Pair (is Struct)
  (prop + a F32)
  (prop + b F32)
)

(fn-do _ sum-pairs _
  (param xs (of Array F32))
  (param ys (of Array F32))
  (param out (of Array F32))
  (for-all (in i (..< 0 (. out length)))
    (let p (call Pair ([] xs i) ([] ys i)))
    (= ([] out i) (+ (. p a) (. p b)))
  )
)

(main
  (let xs (call (of Array F32) 4))
  (let ys (call (of Array F32) 4))
  (let out (call (of Array F32) 4))
  (for (in i (..< 0 4))
    (= ([] xs i) (as i F32))
    (= ([] ys i) 10.0f32)
  )
  (call sum-pairs xs ys out)
  (print ([] out 3))
)
```

```stderr
```

```output
13
```

### Varying branch if-converts cleanly with no widening warning

```brix warn
(import /core)

(fn-do _ clamp-positive _
  (param xs (of Array F32))
  (for-all (in i (..< 0 (. xs length)))
    (let v ([] xs i))
    (let r v)
    (if (< v 0.0f32)
      (= r 0.0f32)
    )
    (= ([] xs i) r)
  )
)

(main
  (let xs (call (of Array F32) 4))
  (= ([] xs 0) -2.0f32)
  (= ([] xs 1) 3.0f32)
  (= ([] xs 2) -1.0f32)
  (= ([] xs 3) 4.0f32)
  (call clamp-positive xs)
  (print (str ([] xs 0) " " ([] xs 1)))
)
```

```stderr
```

```output
0 3
```

### Nested struct and struct if-expr split and if-convert cleanly

```brix warn
(import /core)

(type + Pair (is Struct)
  (prop + a F32)
  (prop + b F32)
)

(type + Box (is Struct)
  (prop + lo Pair)
  (prop + hi Pair)
)

(fn-do _ transform-boxes _
  (param xs (of Array F32))
  (param out (of Array F32))
  (let bias (call Pair 1.0f32 2.0f32))
  (for-all (in i (..< 0 (. out length)))
    (let x ([] xs i))
    (let p (if-expr (< x 0.0f32) (call Pair 0.0f32 (- x)) (call Pair x 1.0f32)))
    (let b (call Box p (call Pair (+ (. p a) (. bias a)) (+ (. p b) (. bias b)))))
    (= ([] out i) (+ (+ (. b lo a) (. b lo b)) (+ (. b hi a) (. b hi b))))
  )
)

(main
  (let xs (call (of Array F32) 4))
  (let out (call (of Array F32) 4))
  (= ([] xs 0) -3.0f32)
  (= ([] xs 1) 2.0f32)
  (= ([] xs 2) 0.0f32)
  (= ([] xs 3) -1.0f32)
  (call transform-boxes xs out)
  (print (str ([] out 0) " " ([] out 1) " " ([] out 2) " " ([] out 3)))
)
```

```stderr
```

```output
9 9 5 5
```

### Guarded own-row store and chained logic if-convert cleanly

```brix warn
(import /core)

(fn-do _ selective-scale _
  (param xs (of Array F32))
  (param out (of Array F32))
  (for-all (in i (..< 0 (. out length)))
    (let x ([] xs i))
    (if (and (> x -2.0f32) (or (< x 0.0f32) (> x 3.0f32)))
      (= ([] out i) (* x 2.0f32))
    )
  )
)

(main
  (let xs (call (of Array F32) 5))
  (let out (call (of Array F32) 5))
  (= ([] xs 0) -3.0f32)
  (= ([] xs 1) -1.0f32)
  (= ([] xs 2) 2.0f32)
  (= ([] xs 3) 4.0f32)
  (= ([] xs 4) 0.0f32)
  (for (in i (..< 0 5))
    (= ([] out i) 99.0f32)
  )
  (call selective-scale xs out)
  (print (str ([] out 0) " " ([] out 1) " " ([] out 2) " " ([] out 3) " " ([] out 4)))
)
```

```stderr
```

```output
99 -2 99 8 99
```

### Early continue with reduction if-converts cleanly

```brix warn
(import /core)

(fn-do _ sum-positive F32
  (param xs (of Array F32))
  (let total 0.0f32)
  (for-all (in i (..< 0 (. xs length)))
    (let x ([] xs i))
    (if (<= x 0.0f32)
      (continue)
    )
    (+= total x)
  )
  (return total)
)

(main
  (let xs (call (of Array F32) 6))
  (= ([] xs 0) -4.0f32)
  (= ([] xs 1) 2.5f32)
  (= ([] xs 2) 0.0f32)
  (= ([] xs 3) 3.5f32)
  (= ([] xs 4) -1.0f32)
  (= ([] xs 5) 4.0f32)
  (print (call sum-positive xs))
)
```

```stderr
```

```output
10
```

### Varying branch inside uniform inner loop if-converts cleanly

```brix warn
(import /core)

(fn-do _ iterate-clamp _
  (param xs (of Array F32))
  (for-all (in i (..< 0 (. xs length)))
    (let acc ([] xs i))
    (for (in k (..< 0 4))
      (if (< acc 5.0f32)
        (= acc (+ acc (as k F32)))
        (else
          (= acc (* acc 0.5f32))
        )
      )
    )
    (= ([] xs i) acc)
  )
)

(main
  (let xs (call (of Array F32) 3))
  (= ([] xs 0) 0.0f32)
  (= ([] xs 1) 4.0f32)
  (= ([] xs 2) 8.0f32)
  (call iterate-clamp xs)
  (print (str ([] xs 0) " " ([] xs 1) " " ([] xs 2)))
)
```

```stderr
```

```output
6 5.5 5.5
```

### Own-row struct column in table splits cleanly

```brix warn
(import /core/table)

(type + Vertex (is Struct)
  (prop + pos (tuple (: x F32) (: y F32)))
)

(fn-do _ shift-vertices _
  (param t (of Table Vertex))
  (for-all (in r t)
    (= (. r pos) (tuple (+ (. r pos x) 1.5f32) (* (. r pos y) 2.0f32)))
  )
)

(main
  (let t (call (of Table Vertex) 4))
  (for (in i (..< 0 4))
    (= (. ([] t i) pos) (tuple (as i F32) (as (+ i 1) F32)))
  )
  (call shift-vertices t)
  (print (str (. ([] t 2) pos x) " " (. ([] t 2) pos y)))
)
```

```stderr
```

```output
3.5 6
```

### Unsplittable managed struct still reports splitting blocker

```brix warn
(import /core)

(type + Tagged (is Struct)
  (prop + label String)
  (prop + v F32)
)

(fn-do _ copy-tagged _
  (param xs (of Array F32))
  (param out (of Array F32))
  (for-all (in i (..< 0 (. out length)))
    (let t (call Tagged "ok" ([] xs i)))
    (= ([] out i) (. t v))
  )
)

(main
  (let xs (call (of Array F32) 4))
  (let out (call (of Array F32) 4))
  (for (in i (..< 0 4))
    (= ([] xs i) (as (+ i 1) F32))
  )
  (call copy-tagged xs out)
  (print ([] out 3))
)
```

```stderr
Warning: Cannot widen for-all: struct Tagged cannot be split (managed leaves)
<no file:12>
      (for-all (in i (..< 0 (. out length)))
      ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^
```

```output
4
```

### Unconvertible varying branch still reports precise blocker

```brix warn
(import /core)

(fn-do _ safe-divide _
  (param xs (of Array I32))
  (param ys (of Array I32))
  (param out (of Array I32))
  (for-all (in i (..< 0 (. out length)))
    (let d ([] ys i))
    (let r 0i32)
    (if (!= d 0i32)
      (= r (/ ([] xs i) d))
    )
    (= ([] out i) r)
  )
)

(main
  (let xs (call (of Array I32) 4))
  (let ys (call (of Array I32) 4))
  (let out (call (of Array I32) 4))
  (= ([] xs 0) 20i32)
  (= ([] xs 1) 15i32)
  (= ([] xs 2) 12i32)
  (= ([] xs 3) 9i32)
  (= ([] ys 0) 4i32)
  (= ([] ys 1) 0i32)
  (= ([] ys 2) 3i32)
  (= ([] ys 3) 0i32)
  (call safe-divide xs ys out)
  (print (str ([] out 0) " " ([] out 1) " " ([] out 2) " " ([] out 3)))
)
```

```stderr
Warning: Cannot widen for-all: varying branch cannot be if-converted (may trap on integer division)
<no file:8>
      (for-all (in i (..< 0 (. out length)))
      ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^
Warning: Cannot widen for-all: op has no lane mapping yet: integer divide (i32)
<no file:8>
      (for-all (in i (..< 0 (. out length)))
      ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^
```

```output
5 0 4 0
```

### Leftover call reports callee and inliner reason

```brix warn
(import /core)

(fn-expr _ s17 F32 @inline (param v F32) (+ v 1.0f32))
(fn-expr _ s16 F32 @inline (param v F32) (+ (call s17 v) 1.0f32))
(fn-expr _ s15 F32 @inline (param v F32) (+ (call s16 v) 1.0f32))
(fn-expr _ s14 F32 @inline (param v F32) (+ (call s15 v) 1.0f32))
(fn-expr _ s13 F32 @inline (param v F32) (+ (call s14 v) 1.0f32))
(fn-expr _ s12 F32 @inline (param v F32) (+ (call s13 v) 1.0f32))
(fn-expr _ s11 F32 @inline (param v F32) (+ (call s12 v) 1.0f32))
(fn-expr _ s10 F32 @inline (param v F32) (+ (call s11 v) 1.0f32))
(fn-expr _ s9 F32 @inline (param v F32) (+ (call s10 v) 1.0f32))
(fn-expr _ s8 F32 @inline (param v F32) (+ (call s9 v) 1.0f32))
(fn-expr _ s7 F32 @inline (param v F32) (+ (call s8 v) 1.0f32))
(fn-expr _ s6 F32 @inline (param v F32) (+ (call s7 v) 1.0f32))
(fn-expr _ s5 F32 @inline (param v F32) (+ (call s6 v) 1.0f32))
(fn-expr _ s4 F32 @inline (param v F32) (+ (call s5 v) 1.0f32))
(fn-expr _ s3 F32 @inline (param v F32) (+ (call s4 v) 1.0f32))
(fn-expr _ s2 F32 @inline (param v F32) (+ (call s3 v) 1.0f32))
(fn-expr _ s1 F32 @inline (param v F32) (+ (call s2 v) 1.0f32))

(fn-do _ deep-apply _
  (param xs (of Array F32))
  (for-all (in i (..< 0 (. xs length)))
    (= ([] xs i) (call s1 ([] xs i)))
  )
)

(main
  (let xs (call (of Array F32) 4))
  (for (in i (..< 0 4))
    (= ([] xs i) (as i F32))
  )
  (call deep-apply xs)
  (print ([] xs 2))
)
```

```stderr
Warning: Cannot widen for-all: leftover call to __source__:s17 (inliner depth limit)
<no file:24>
      (for-all (in i (..< 0 (. xs length)))
      ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^
```

```output
19
```

### Widened saxpy matches scalar across tails, sub-vector lengths, chunk boundaries, and unaligned slices

```brix warn
(import /core)
(import /core/lanes)

(fn-do _ saxpy-wide _
  (param x (of Array F32))
  (param y (of Array F32))
  (param scale F32)
  (for-all (in index (..< 0 (. y length)))
    (= ([] y index) (+ ([] y index) (* scale ([] x index))))
  )
)

(fn-do _ saxpy-scalar _
  (param x (of Array F32))
  (param y (of Array F32))
  (param scale F32)
  (for (in index (..< 0 (. y length)))
    (= ([] y index) (+ ([] y index) (* scale ([] x index))))
  )
)

(fn-do _ check-length Bool
  (param n Size)
  (let x (call (of Array F32) n))
  (let y-wide (call (of Array F32) n))
  (let y-ref (call (of Array F32) n))
  (for (in i (..< 0 n))
    (let xv (* (as (- (% (* i 17) 31) 15) F32) 0.125f32))
    (let yv (* (as (- (% (* i 13) 29) 14) F32) 0.0625f32))
    (= ([] x i) xv)
    (= ([] y-wide i) yv)
    (= ([] y-ref i) yv)
  )
  (call saxpy-wide x y-wide 0.375f32)
  (call saxpy-scalar x y-ref 0.375f32)
  (call saxpy-wide x y-wide -0.3125f32)
  (call saxpy-scalar x y-ref -0.3125f32)
  (for (in i (..< 0 n))
    (if (!= (call (of bits U32) ([] y-wide i)) (call (of bits U32) ([] y-ref i)))
      (return false)
    )
  )
  (return true)
)

(main
  (let sizes (list 0 1 2 3 4 5 6 7 8 15 16 17 61 62 63 64 65 66 67 68 127 128 129 130 131))
  (let ok-lengths true)
  (for (in n sizes)
    (if (not (call check-length n))
      (= ok-lengths false)
    )
  )
  (let buf-x (call (of Array F32) 80))
  (let buf-yw (call (of Array F32) 80))
  (let buf-yr (call (of Array F32) 80))
  (for (in i (..< 0 80))
    (= ([] buf-x i) (* (as (- i 40) F32) 0.25f32))
    (= ([] buf-yw i) (* (as i F32) 0.5f32))
    (= ([] buf-yr i) (* (as i F32) 0.5f32))
  )
  (let ok-slices true)
  (for (in off (..< 1 4))
    (let len 67)
    (call saxpy-wide ([] buf-x (..< off (+ off len))) ([] buf-yw (..< off (+ off len))) 1.25f32)
    (call saxpy-scalar ([] buf-x (..< off (+ off len))) ([] buf-yr (..< off (+ off len))) 1.25f32)
  )
  (for (in i (..< 0 80))
    (if (!= (call (of bits U32) ([] buf-yw i)) (call (of bits U32) ([] buf-yr i)))
      (= ok-slices false)
    )
  )
  (print (str ok-lengths " " ok-slices))
)
```

```stderr
```

```output
true true
```

### Widened F32 preserves NaN, negative zero, float math, and avoids implicit FMA contraction

```brix warn
(import /core)
(import /core/intrinsics)
(import /core/lanes)

(fn-do _ mul-add-no-fma _
  (param a (of Array F32))
  (param x (of Array F32))
  (param y (of Array F32))
  (param out (of Array F32))
  (for-all (in i (..< 0 (. out length)))
    (= ([] out i) (+ ([] y i) (* ([] a i) ([] x i))))
  )
)

(fn-do _ explicit-fma-wide _
  (param a (of Array F32))
  (param x (of Array F32))
  (param y (of Array F32))
  (param out (of Array F32))
  (for-all (in i (..< 0 (. out length)))
    (= ([] out i) (call fma ([] a i) ([] x i) ([] y i)))
  )
)

(fn-do _ edge-math-wide _
  (param a (of Array F32))
  (param b (of Array F32))
  (param out-add (of Array F32))
  (param out-min (of Array F32))
  (param out-max (of Array F32))
  (param out-neg (of Array F32))
  (for-all (in i (..< 0 (. a length)))
    (let va ([] a i))
    (let vb ([] b i))
    (= ([] out-add i) (+ va vb))
    (= ([] out-min i) (call min va vb))
    (= ([] out-max i) (call max va vb))
    (= ([] out-neg i) (- va))
  )
)

(main
  (let n Size 11)
  (let a (call (of Array F32) n))
  (let x (call (of Array F32) n))
  (let y (call (of Array F32) n))
  (let out-sep (call (of Array F32) n))
  (let out-fma (call (of Array F32) n))
  (let a-val (call (of bits F32) 0x3f800400u32))
  (let x-val (call (of bits F32) 0x3f7ff800u32))
  (for (in i (..< 0 n))
    (= ([] a i) a-val)
    (= ([] x i) x-val)
    (= ([] y i) -1.0f32)
  )
  (call mul-add-no-fma a x y out-sep)
  (call explicit-fma-wide a x y out-fma)
  (let ok-no-fma true)
  (let ok-fma true)
  (for (in i (..< 0 n))
    (let ref-sep (+ ([] y i) (* ([] a i) ([] x i))))
    (let ref-fma (call fma ([] a i) ([] x i) ([] y i)))
    (let b-sep (call (of bits U32) ([] out-sep i)))
    (let b-fma (call (of bits U32) ([] out-fma i)))
    (if (or (!= b-sep (call (of bits U32) ref-sep)) (== b-sep b-fma))
      (= ok-no-fma false)
    )
    (if (!= b-fma (call (of bits U32) ref-fma))
      (= ok-fma false)
    )
  )
  (let m Size 10)
  (let ea (call (of Array F32) m))
  (let eb (call (of Array F32) m))
  (let neg-zero (call (of bits F32) 0x80000000u32))
  (let pos-zero 0.0f32)
  (let qnan (call (of bits F32) 0x7fc00000u32))
  (let pos-inf (call (of bits F32) 0x7f800000u32))
  (let neg-inf (call (of bits F32) 0xff800000u32))
  (= ([] ea 0) neg-zero)
  (= ([] eb 0) neg-zero)
  (= ([] ea 1) neg-zero)
  (= ([] eb 1) pos-zero)
  (= ([] ea 2) pos-zero)
  (= ([] eb 2) neg-zero)
  (= ([] ea 3) qnan)
  (= ([] eb 3) 1.0f32)
  (= ([] ea 4) 1.0f32)
  (= ([] eb 4) qnan)
  (= ([] ea 5) pos-inf)
  (= ([] eb 5) neg-inf)
  (= ([] ea 6) neg-zero)
  (= ([] eb 6) -0.0f32)
  (= ([] ea 7) -2.5f32)
  (= ([] eb 7) 2.5f32)
  (= ([] ea 8) neg-zero)
  (= ([] eb 8) pos-zero)
  (= ([] ea 9) qnan)
  (= ([] eb 9) neg-zero)
  (let r-add (call (of Array F32) m))
  (let r-min (call (of Array F32) m))
  (let r-max (call (of Array F32) m))
  (let r-neg (call (of Array F32) m))
  (call edge-math-wide ea eb r-add r-min r-max r-neg)
  (let ok-edges true)
  (for (in i (..< 0 m))
    (let va ([] ea i))
    (let vb ([] eb i))
    (let s-add (+ va vb))
    (let s-min (call min va vb))
    (let s-max (call max va vb))
    (let s-neg (- va))
    (if (!= (call (of bits U32) ([] r-add i)) (call (of bits U32) s-add))
      (= ok-edges false)
    )
    (if (!= (call (of bits U32) ([] r-min i)) (call (of bits U32) s-min))
      (= ok-edges false)
    )
    (if (!= (call (of bits U32) ([] r-max i)) (call (of bits U32) s-max))
      (= ok-edges false)
    )
    (if (!= (call (of bits U32) ([] r-neg i)) (call (of bits U32) s-neg))
      (= ok-edges false)
    )
  )
  (let ok-sign (and (== (call (of bits U32) ([] r-add 0)) 0x80000000u32) (== (call (of bits U32) ([] r-add 1)) 0x00000000u32) (== (call (of bits U32) ([] r-min 1)) 0x80000000u32) (== (call (of bits U32) ([] r-max 1)) 0x00000000u32) (== (call (of bits U32) ([] r-neg 0)) 0x00000000u32) (== (call (of bits U32) ([] r-neg 2)) 0x80000000u32)))
  (print (str ok-no-fma " " ok-fma " " ok-edges " " ok-sign))
)
```

```stderr
```

```output
true true true true
```

### Widened 32-bit integer, bitwise, cast, range index, and table columns match scalar

```brix warn
(import /core)
(import /core/intrinsics)
(import /core/lanes)
(import /core/table)

(type + Sample (is Struct)
  (prop + a F32)
  (prop + b F32)
  (prop + c F32)
)

(type + IndexRow (is Struct)
  (prop + x I32)
  (prop + out I32)
)

(fn-do _ range-zipped-table-wide _
  (param t (of Table IndexRow))
  (param shift I32)
  (for-all (in idx (..< 0i32 (as (. t length) I32)))
    (and-for (in r t)
      (let v (+ (* (. r x) 3i32) (/lshift/ idx shift)))
      (= (. r out) (/xor/ v idx))
    )
  )
)

(fn-do _ int-ops-pure-wide _
  (param xs (of Array I32))
  (param ys (of Array I32))
  (param us (of Array U32))
  (param out (of Array I32))
  (param uout (of Array U32))
  (param shift I32)
  (for-all (in idx (..< 0 (. out length)))
    (let x ([] xs idx))
    (let y ([] ys idx))
    (let u ([] us idx))
    (let a (+ (* x 3i32) (- y)))
    (let b (/xor/ (/rshift/ a 2i32) (/lshift/ y shift)))
    (let c (/and/ (/xor/ x -1i32) 0x00ff00ffi32))
    (let f (call (of bits I32) (call trunc (call round (call ceil (as b F32))))))
    (= ([] out idx) (+ a (+ b (+ c f))))
    (= ([] uout idx) (/xor/ (/zrshift/ (* u 2654435761u32) 7u32) (/lshift/ u 5u32)))
  )
)

(fn-do _ table-soa-wide _
  (param t (of Table Sample))
  (param scale F32)
  (for-all (in r t)
    (= (. r c) (call sqrt (+ (call abs (* (. r a) scale)) (call floor (. r b)))))
  )
)

(fn-do _ table-span-wide _
  (param s (of TableSpan Sample))
  (param bias F32)
  (for-all (in r s)
    (= (. r c) (+ (. r a) (* (. r b) bias)))
  )
)

(main
  (let n Size 71)
  (let xs (call (of Array I32) n))
  (let ys (call (of Array I32) n))
  (let us (call (of Array U32) n))
  (let out-w (call (of Array I32) n))
  (let out-r (call (of Array I32) n))
  (let uout-w (call (of Array U32) n))
  (let uout-r (call (of Array U32) n))
  (for (in i (..< 0 n))
    (= ([] xs i) (- (* (as i I32) 1000003i32) 50000000i32))
    (= ([] ys i) (- (* (as i I32) 7i32) 30i32))
    (= ([] us i) (+ (* (as i U32) 999983u32) 0x80000001u32))
  )
  (call int-ops-pure-wide xs ys us out-w uout-w 3i32)
  (for (in idx (..< 0 n))
    (let x ([] xs idx))
    (let y ([] ys idx))
    (let u ([] us idx))
    (let a (+ (* x 3i32) (- y)))
    (let b (/xor/ (/rshift/ a 2i32) (/lshift/ y 3i32)))
    (let c (/and/ (/xor/ x -1i32) 0x00ff00ffi32))
    (let f (call (of bits I32) (call trunc (call round (call ceil (as b F32))))))
    (= ([] out-r idx) (+ a (+ b (+ c f))))
    (= ([] uout-r idx) (/xor/ (/zrshift/ (* u 2654435761u32) 7u32) (/lshift/ u 5u32)))
  )
  (let ok-int true)
  (for (in i (..< 0 n))
    (if (or (!= ([] out-w i) ([] out-r i)) (!= ([] uout-w i) ([] uout-r i)))
      (= ok-int false)
    )
  )
  (let itbl (call (of Table IndexRow) 69))
  (for (in i (..< 0 69))
    (= (. ([] itbl i) x) (- (* (as i I32) 5i32) 100i32))
  )
  (call range-zipped-table-wide itbl 2i32)
  (let ok-range true)
  (for (in i (..< 0 69))
    (let idx (as i I32))
    (let want (/xor/ (+ (* (. ([] itbl i) x) 3i32) (/lshift/ idx 2i32)) idx))
    (if (!= (. ([] itbl i) out) want)
      (= ok-range false)
    )
  )
  (let tbl (call (of Table Sample) 70))
  (let ref-c (call (of Array F32) 70))
  (for (in i (..< 0 70))
    (let va (* (as (- i 35) F32) 0.5f32))
    (let vb (+ (* (as i F32) 0.25f32) 1.0f32))
    (= (. ([] tbl i) a) va)
    (= (. ([] tbl i) b) vb)
    (= ([] ref-c i) (call sqrt (+ (call abs (* va 1.5f32)) (call floor vb))))
  )
  (call table-soa-wide tbl 1.5f32)
  (let ok-table true)
  (for (in i (..< 0 70))
    (if (!= (call (of bits U32) (. ([] tbl i) c)) (call (of bits U32) ([] ref-c i)))
      (= ok-table false)
    )
  )
  (call table-span-wide ([] tbl (..< 3 68)) -0.5f32)
  (let ok-span true)
  (for (in i (..< 3 68))
    (let want (+ (. ([] tbl i) a) (* (. ([] tbl i) b) -0.5f32)))
    (if (!= (call (of bits U32) (. ([] tbl i) c)) (call (of bits U32) want))
      (= ok-span false)
    )
  )
  (print (str ok-int " " ok-range " " ok-table " " ok-span))
)
```

```stderr
```

```output
true true true true
```

### Widened for-all still rejects aliased storage via the overlap guard

```brix warn
(import /core)

(fn-do _ saxpy _
  (param x (of Array F32))
  (param y (of Array F32))
  (param scale F32)
  (for-all (in index (..< 0 (. y length)))
    (= ([] y index) (+ ([] y index) (* scale ([] x index))))
  )
)

(fn-do _ panics-overlap Bool
  (param action (fn-type Void))
  (let msg (call (of Array String) 1))
  (= ([] msg 0) "")
  (let attempt
    (do-new
      (call action)
      (on-failure failure
        (= ([] msg 0) (as failure String))
      )
    )
  )
  (call (. attempt wait))
  (return (== ([] msg 0) "for-all containers share overlapping storage"))
)

(main
  (let a (call (of Array F32) 32))
  (for (in i (..< 0 32))
    (= ([] a i) (as i F32))
  )
  (let same (call panics-overlap (=> () :do (call saxpy a a 2.0f32))))
  (let shifted-1 (call panics-overlap (=> () :do (call saxpy ([] a (..< 0 16)) ([] a (..< 1 17)) 2.0f32))))
  (let shifted-3 (call panics-overlap (=> () :do (call saxpy ([] a (..< 0 16)) ([] a (..< 3 19)) 2.0f32))))
  (let disjoint-ok true)
  (call saxpy ([] a (..< 0 16)) ([] a (..< 16 32)) 2.0f32)
  (if (!= ([] a 19) 25.0f32)
    (= disjoint-ok false)
  )
  (print (str same " " shifted-1 " " shifted-3 " " disjoint-ok))
)
```

```stderr
```

```output
true true true true
```

### Widened left-broadcast multiply and fma preserve NaN payload order

```brix warn
(import /core)
(import /core/intrinsics)
(import /core/lanes)

(fn-do _ left-broadcast-mul _
  (param coeffs F32x4)
  (param xs (of Array F32))
  (param out (of Array F32))
  (for-all (in i (..< 0 (. out length)))
    (= ([] out i) (* (. coeffs y) ([] xs i)))
  )
)

(fn-do _ left-broadcast-fma _
  (param coeffs F32x4)
  (param xs (of Array F32))
  (param ys (of Array F32))
  (param out (of Array F32))
  (for-all (in i (..< 0 (. out length)))
    (= ([] out i) (call fma (. coeffs y) ([] xs i) ([] ys i)))
  )
)

(fn-do _ right-broadcast-mul _
  (param coeffs F32x4)
  (param xs (of Array F32))
  (param out (of Array F32))
  (for-all (in i (..< 0 (. out length)))
    (= ([] out i) (* ([] xs i) (. coeffs y)))
  )
)

(fn-do _ right-broadcast-fma _
  (param coeffs F32x4)
  (param xs (of Array F32))
  (param ys (of Array F32))
  (param out (of Array F32))
  (for-all (in i (..< 0 (. out length)))
    (= ([] out i) (call fma ([] xs i) (. coeffs y) ([] ys i)))
  )
)

(main
  (let nan1 (call (of bits F32) 0x7fc00001u32))
  (let nan2 (call (of bits F32) 0x7fc00002u32))
  (let coeffs (call F32x4 0.5f32 nan1 2.0f32 3.0f32))
  (let n Size 5)
  (let xs (call (of Array F32) n))
  (let ys (call (of Array F32) n))
  (let out-lmul (call (of Array F32) n))
  (let out-lfma (call (of Array F32) n))
  (let out-rmul (call (of Array F32) n))
  (let out-rfma (call (of Array F32) n))
  (for (in i (..< 0 n))
    (= ([] xs i) nan2)
    (= ([] ys i) 1.0f32)
  )
  (call left-broadcast-mul coeffs xs out-lmul)
  (call left-broadcast-fma coeffs xs ys out-lfma)
  (call right-broadcast-mul coeffs xs out-rmul)
  (call right-broadcast-fma coeffs xs ys out-rfma)
  (let ok-lmul true)
  (let ok-lfma true)
  (let ok-rmul true)
  (let ok-rfma true)
  (for (in i (..< 0 n))
    (let ref-lmul (call (of bits U32) (* (. coeffs y) ([] xs i))))
    (let ref-lfma (call (of bits U32) (call fma (. coeffs y) ([] xs i) ([] ys i))))
    (let ref-rmul (call (of bits U32) (* ([] xs i) (. coeffs y))))
    (let ref-rfma (call (of bits U32) (call fma ([] xs i) (. coeffs y) ([] ys i))))
    (let got-lmul (call (of bits U32) ([] out-lmul i)))
    (let got-lfma (call (of bits U32) ([] out-lfma i)))
    (let got-rmul (call (of bits U32) ([] out-rmul i)))
    (let got-rfma (call (of bits U32) ([] out-rfma i)))
    (if (or (!= got-lmul ref-lmul) (!= got-lmul 0x7fc00001u32))
      (= ok-lmul false)
    )
    (if (or (!= got-lfma ref-lfma) (!= got-lfma 0x7fc00001u32))
      (= ok-lfma false)
    )
    (if (or (!= got-rmul ref-rmul) (!= got-rmul 0x7fc00002u32))
      (= ok-rmul false)
    )
    (if (or (!= got-rfma ref-rfma) (!= got-rfma 0x7fc00002u32))
      (= ok-rfma false)
    )
  )
  (print (str ok-lmul " " ok-lfma " " ok-rmul " " ok-rfma))
)
```

```stderr
```

```output
true true true true
```

### Widened strided struct arrays (strides 8, 12, 16) match scalar across tails 0-3 and chunk boundaries

```brix warn
(import /core)
(import /core/intrinsics)
(import /core/lanes)

(type + Vec2S (is Struct)
  (prop + x F32)
  (prop + y F32)
)

(type + Vec3S (is Struct)
  (prop + x F32)
  (prop + y F32)
  (prop + z F32)
)

(type + QuadS (is Struct)
  (prop + a F32)
  (prop + b I32)
  (prop + c U32)
  (prop + d F32)
)

(fn-do _ rot-vec2-wide _
  (param src (of Array Vec2S))
  (param dst (of Array Vec2S))
  (param c F32)
  (param s F32)
  (for-all (in i (..< 0 (. src length)))
    (let p ([] src i))
    (= ([] dst i) (call Vec2S (- (* c (. p x)) (* s (. p y))) (+ (* s (. p x)) (* c (. p y)))))
  )
)

(fn-do _ rot-vec2-ref _
  (param src (of Array Vec2S))
  (param dst (of Array Vec2S))
  (param c F32)
  (param s F32)
  (for (in i (..< 0 (. src length)))
    (let p ([] src i))
    (= ([] dst i) (call Vec2S (- (* c (. p x)) (* s (. p y))) (+ (* s (. p x)) (* c (. p y)))))
  )
)

(fn-do _ norm-vec3-wide _
  (param src (of Array Vec3S))
  (param dst (of Array Vec3S))
  (for-all (in i (..< 0 (. src length)))
    (let p ([] src i))
    (let x (. p x))
    (let y (. p y))
    (let z (. p z))
    (let inv (/ 1.0f32 (call sqrt (+ (+ (* x x) (* y y)) (* z z)))))
    (= ([] dst i) (call Vec3S (* x inv) (* y inv) (* z inv)))
  )
)

(fn-do _ norm-vec3-ref _
  (param src (of Array Vec3S))
  (param dst (of Array Vec3S))
  (for (in i (..< 0 (. src length)))
    (let p ([] src i))
    (let x (. p x))
    (let y (. p y))
    (let z (. p z))
    (let inv (/ 1.0f32 (call sqrt (+ (+ (* x x) (* y y)) (* z z)))))
    (= ([] dst i) (call Vec3S (* x inv) (* y inv) (* z inv)))
  )
)

(fn-do _ xform-vec3-wide _
  (param src (of Array Vec3S))
  (param dst (of Array Vec3S))
  (param c0 F32x4)
  (param c1 F32x4)
  (param c2 F32x4)
  (param c3 F32x4)
  (let m00 (. c0 x))
  (let m01 (. c0 y))
  (let m02 (. c0 z))
  (let m10 (. c1 x))
  (let m11 (. c1 y))
  (let m12 (. c1 z))
  (let m20 (. c2 x))
  (let m21 (. c2 y))
  (let m22 (. c2 z))
  (let m30 (. c3 x))
  (let m31 (. c3 y))
  (let m32 (. c3 z))
  (for-all (in i (..< 0 (. src length)))
    (let p ([] src i))
    (let x (. p x))
    (let y (. p y))
    (let z (. p z))
    (= ([] dst i)
      (call Vec3S
        (block
          (arg (+ (+ (+ (* m00 x) (* m10 y)) (* m20 z)) m30))
          (arg (+ (+ (+ (* m01 x) (* m11 y)) (* m21 z)) m31))
          (arg (+ (+ (+ (* m02 x) (* m12 y)) (* m22 z)) m32))
        )
      )
    )
  )
)

(fn-do _ xform-vec3-ref _
  (param src (of Array Vec3S))
  (param dst (of Array Vec3S))
  (param c0 F32x4)
  (param c1 F32x4)
  (param c2 F32x4)
  (param c3 F32x4)
  (let m00 (. c0 x))
  (let m01 (. c0 y))
  (let m02 (. c0 z))
  (let m10 (. c1 x))
  (let m11 (. c1 y))
  (let m12 (. c1 z))
  (let m20 (. c2 x))
  (let m21 (. c2 y))
  (let m22 (. c2 z))
  (let m30 (. c3 x))
  (let m31 (. c3 y))
  (let m32 (. c3 z))
  (for (in i (..< 0 (. src length)))
    (let p ([] src i))
    (let x (. p x))
    (let y (. p y))
    (let z (. p z))
    (= ([] dst i)
      (call Vec3S
        (block
          (arg (+ (+ (+ (* m00 x) (* m10 y)) (* m20 z)) m30))
          (arg (+ (+ (+ (* m01 x) (* m11 y)) (* m21 z)) m31))
          (arg (+ (+ (+ (* m02 x) (* m12 y)) (* m22 z)) m32))
        )
      )
    )
  )
)

(fn-do _ mix-quad-wide _
  (param src (of Array QuadS))
  (param dst (of Array QuadS))
  (param bias F32)
  (for-all (in i (..< 0 (. src length)))
    (let q ([] src i))
    (let na (+ (* (. q a) 1.5f32) (. q d)))
    (let nb (+ (* (. q b) 3i32) -7i32))
    (let nc (/xor/ (/lshift/ (. q c) 3u32) 0xa5a5a5a5u32))
    (let nd (- (. q d) bias))
    (= ([] dst i) (call QuadS na nb nc nd))
  )
)

(fn-do _ mix-quad-ref _
  (param src (of Array QuadS))
  (param dst (of Array QuadS))
  (param bias F32)
  (for (in i (..< 0 (. src length)))
    (let q ([] src i))
    (let na (+ (* (. q a) 1.5f32) (. q d)))
    (let nb (+ (* (. q b) 3i32) -7i32))
    (let nc (/xor/ (/lshift/ (. q c) 3u32) 0xa5a5a5a5u32))
    (let nd (- (. q d) bias))
    (= ([] dst i) (call QuadS na nb nc nd))
  )
)

(fn-expr _ same-f32 Bool
  (param a F32)
  (param b F32)
  (== (call (of bits U32) a) (call (of bits U32) b))
)

(fn-do _ check-size Bool
  (param n Size)
  (let v2-in (call (of Array Vec2S) n))
  (let v2-w (call (of Array Vec2S) n))
  (let v2-r (call (of Array Vec2S) n))
  (let v3-in (call (of Array Vec3S) n))
  (let v3-nw (call (of Array Vec3S) n))
  (let v3-nr (call (of Array Vec3S) n))
  (let v3-xw (call (of Array Vec3S) n))
  (let v3-xr (call (of Array Vec3S) n))
  (let q-in (call (of Array QuadS) n))
  (let q-w (call (of Array QuadS) n))
  (let q-r (call (of Array QuadS) n))
  (for (in i (..< 0 n))
    (let fx (* (as (- (% (* i 17) 31) 15) F32) 0.125f32))
    (let fy (* (as (+ (% (* i 13) 29) 1) F32) 0.0625f32))
    (let fz (* (as (- (% (* i 11) 23) 11) F32) 0.25f32))
    (= ([] v2-in i) (call Vec2S fx fy))
    (= ([] v3-in i) (call Vec3S fx fy fz))
    (= ([] q-in i) (call QuadS fx (- (* (as i I32) 19i32) 100i32) (+ (* (as i U32) 2654435761u32) 17u32) fz))
  )
  (let c0 (call F32x4 0.875f32 0.25f32 -0.375f32 0.0f32))
  (let c1 (call F32x4 -0.25f32 0.9375f32 0.125f32 0.0f32))
  (let c2 (call F32x4 0.375f32 -0.125f32 0.875f32 0.0f32))
  (let c3 (call F32x4 1.5f32 -2.25f32 0.75f32 1.0f32))
  (call rot-vec2-wide v2-in v2-w 0.6f32 0.8f32)
  (call rot-vec2-ref v2-in v2-r 0.6f32 0.8f32)
  (call norm-vec3-wide v3-in v3-nw)
  (call norm-vec3-ref v3-in v3-nr)
  (call xform-vec3-wide v3-in v3-xw c0 c1 c2 c3)
  (call xform-vec3-ref v3-in v3-xr c0 c1 c2 c3)
  (call mix-quad-wide q-in q-w 0.375f32)
  (call mix-quad-ref q-in q-r 0.375f32)
  (for (in i (..< 0 n))
    (let a2 ([] v2-w i))
    (let b2 ([] v2-r i))
    (if (or (not (call same-f32 (. a2 x) (. b2 x))) (not (call same-f32 (. a2 y) (. b2 y))))
      (return false)
    )
    (let an ([] v3-nw i))
    (let bn ([] v3-nr i))
    (if (or (not (call same-f32 (. an x) (. bn x))) (not (call same-f32 (. an y) (. bn y))) (not (call same-f32 (. an z) (. bn z))))
      (return false)
    )
    (let ax ([] v3-xw i))
    (let bx ([] v3-xr i))
    (if (or (not (call same-f32 (. ax x) (. bx x))) (not (call same-f32 (. ax y) (. bx y))) (not (call same-f32 (. ax z) (. bx z))))
      (return false)
    )
    (let aq ([] q-w i))
    (let bq ([] q-r i))
    (if (or (not (call same-f32 (. aq a) (. bq a))) (!= (. aq b) (. bq b)) (!= (. aq c) (. bq c)) (not (call same-f32 (. aq d) (. bq d))))
      (return false)
    )
  )
  (return true)
)

(main
  (let sizes (list 0 1 2 3 4 5 6 7 8 15 16 17 61 62 63 64 65 66 67 68 127 128 129 130 131))
  (let ok-sizes true)
  (for (in n sizes)
    (if (not (call check-size n))
      (= ok-sizes false)
    )
  )
  (let buf-in (call (of Array Vec3S) 80))
  (let buf-w (call (of Array Vec3S) 80))
  (let buf-r (call (of Array Vec3S) 80))
  (for (in i (..< 0 80))
    (= ([] buf-in i) (call Vec3S (* (as (- i 40) F32) 0.125f32) (+ (* (as i F32) 0.0625f32) 0.5f32) -0.75f32))
    (= ([] buf-w i) (call Vec3S 9.0f32 8.0f32 7.0f32))
    (= ([] buf-r i) (call Vec3S 9.0f32 8.0f32 7.0f32))
  )
  (for (in off (..< 1 4))
    (call norm-vec3-wide ([] buf-in (..< off (+ off 67))) ([] buf-w (..< off (+ off 67))))
    (call norm-vec3-ref ([] buf-in (..< off (+ off 67))) ([] buf-r (..< off (+ off 67))))
  )
  (let ok-slices true)
  (for (in i (..< 0 80))
    (let aw ([] buf-w i))
    (let ar ([] buf-r i))
    (if (or (not (call same-f32 (. aw x) (. ar x))) (not (call same-f32 (. aw y) (. ar y))) (not (call same-f32 (. aw z) (. ar z))))
      (= ok-slices false)
    )
  )
  (let edge-in (call (of Array Vec3S) 8))
  (let edge-w (call (of Array Vec3S) 8))
  (let edge-r (call (of Array Vec3S) 8))
  (let f-a (call (of bits F32) 0x3f800400u32))
  (let f-x (call (of bits F32) 0x3f7ff800u32))
  (let neg0 (call (of bits F32) 0x80000000u32))
  (let qnan1 (call (of bits F32) 0x7fc00123u32))
  (let qnan2 (call (of bits F32) 0x7fc00456u32))
  (for (in i (..< 0 8))
    (= ([] edge-in i) (call Vec3S f-x neg0 0.0f32))
  )
  (= ([] edge-in 2) (call Vec3S qnan2 neg0 1.0f32))
  (= ([] edge-in 5) (call Vec3S 0.0f32 qnan2 neg0))
  (let ec0 (call F32x4 f-a qnan1 0.5f32 0.0f32))
  (let ec1 (call F32x4 1.0f32 2.0f32 -1.0f32 0.0f32))
  (let ec2 (call F32x4 0.0f32 1.0f32 1.0f32 0.0f32))
  (let ec3 (call F32x4 -1.0f32 neg0 0.0f32 1.0f32))
  (call xform-vec3-wide edge-in edge-w ec0 ec1 ec2 ec3)
  (call xform-vec3-ref edge-in edge-r ec0 ec1 ec2 ec3)
  (let ok-edges true)
  (for (in i (..< 0 8))
    (let aw ([] edge-w i))
    (let ar ([] edge-r i))
    (if (or (not (call same-f32 (. aw x) (. ar x))) (not (call same-f32 (. aw y) (. ar y))) (not (call same-f32 (. aw z) (. ar z))))
      (= ok-edges false)
    )
  )
  (print (str ok-sizes " " ok-slices " " ok-edges))
)
```

```stderr
```

```output
true true true
```

### Widened mixed read and write of struct arrays (in-place, partial fields, RMW, RAW, mixed contiguous)

```brix warn
(import /core)
(import /core/intrinsics)
(import /core/lanes)

(type + Vec3M (is Struct)
  (prop + x F32)
  (prop + y F32)
  (prop + z F32)
)

(fn-do _ inplace-whole-wide _
  (param pts (of Array Vec3M))
  (param scale F32)
  (for-all (in i (..< 0 (. pts length)))
    (let p ([] pts i))
    (= ([] pts i) (call Vec3M (* (. p x) scale) (+ (. p y) 1.5f32) (- (. p z) (. p x))))
  )
)

(fn-do _ inplace-fields-wide _
  (param pts (of Array Vec3M))
  (for-all (in i (..< 0 (. pts length)))
    (= (. ([] pts i) x) (+ (. ([] pts i) x) 2.0f32))
    (= (. ([] pts i) y) (* (. ([] pts i) y) 0.5f32))
    (= (. ([] pts i) z) (- (. ([] pts i) z) 3.0f32))
  )
)

(fn-do _ partial-read-wide _
  (param pts (of Array Vec3M))
  (param out (of Array F32))
  (for-all (in i (..< 0 (. pts length)))
    (= ([] out i) (+ (. ([] pts i) x) (* (. ([] pts i) z) 2.0f32)))
  )
)

(fn-do _ partial-write-y-wide _
  (param pts (of Array Vec3M))
  (param vals (of Array F32))
  (for-all (in i (..< 0 (. pts length)))
    (= (. ([] pts i) y) (+ ([] vals i) 5.0f32))
  )
)

(fn-do _ partial-rmw-xz-wide _
  (param pts (of Array Vec3M))
  (for-all (in i (..< 0 (. pts length)))
    (let ox (. ([] pts i) x))
    (= (. ([] pts i) x) (* ox 3.0f32))
    (= (. ([] pts i) z) (+ ox 7.0f32))
  )
)

(fn-do _ raw-same-field-wide _
  (param pts (of Array Vec3M))
  (for-all (in i (..< 0 (. pts length)))
    (= (. ([] pts i) x) (+ (. ([] pts i) y) 1.0f32))
    (= (. ([] pts i) y) (* (. ([] pts i) x) 2.0f32))
  )
)

(fn-do _ fill-dup-zero-wide _
  (param pts (of Array Vec3M))
  (for-all (in i (..< 0 (. pts length)))
    (= ([] pts i) (call Vec3M 0.0f32 0.0f32 0.0f32))
  )
)

(fn-do _ mixed-contig-strided-wide _
  (param pts (of Array Vec3M))
  (param weights (of Array F32))
  (param out-pts (of Array Vec3M))
  (param out-len (of Array F32))
  (for-all (in i (..< 0 (. pts length)))
    (let p ([] pts i))
    (let w ([] weights i))
    (let nx (* (. p x) w))
    (let ny (* (. p y) w))
    (let nz (* (. p z) w))
    (= ([] out-pts i) (call Vec3M nx ny nz))
    (= ([] out-len i) (call sqrt (+ (+ (* nx nx) (* ny ny)) (* nz nz))))
  )
)

(fn-expr _ eq32 Bool
  (param a F32)
  (param b F32)
  (== (call (of bits U32) a) (call (of bits U32) b))
)

(fn-expr _ eqv3 Bool
  (param a Vec3M)
  (param b Vec3M)
  (and (call eq32 (. a x) (. b x)) (and (call eq32 (. a y) (. b y)) (call eq32 (. a z) (. b z))))
)

(fn-do _ test-mixed-size Bool
  (param n Size)
  (let pw (call (of Array Vec3M) n))
  (let pr (call (of Array Vec3M) n))
  (let ws (call (of Array F32) n))
  (let out-prw (call (of Array F32) n))
  (let out-prr (call (of Array F32) n))
  (let out-pw (call (of Array Vec3M) n))
  (let out-pr2 (call (of Array Vec3M) n))
  (let out-lw (call (of Array F32) n))
  (let out-lr (call (of Array F32) n))
  (for (in i (..< 0 n))
    (let v (call Vec3M (* (as (- i 20) F32) 0.25f32) (* (as (+ i 3) F32) 0.5f32) (* (as (- 10 i) F32) 0.125f32)))
    (= ([] pw i) v)
    (= ([] pr i) v)
    (= ([] ws i) (+ (* (as (% i 7) F32) 0.25f32) 0.5f32))
  )
  (call inplace-whole-wide pw 1.5f32)
  (for (in i (..< 0 n))
    (let p ([] pr i))
    (= ([] pr i) (call Vec3M (* (. p x) 1.5f32) (+ (. p y) 1.5f32) (- (. p z) (. p x))))
  )
  (call inplace-fields-wide pw)
  (for (in i (..< 0 n))
    (= (. ([] pr i) x) (+ (. ([] pr i) x) 2.0f32))
    (= (. ([] pr i) y) (* (. ([] pr i) y) 0.5f32))
    (= (. ([] pr i) z) (- (. ([] pr i) z) 3.0f32))
  )
  (call partial-read-wide pw out-prw)
  (for (in i (..< 0 n))
    (= ([] out-prr i) (+ (. ([] pr i) x) (* (. ([] pr i) z) 2.0f32)))
  )
  (call partial-write-y-wide pw ws)
  (for (in i (..< 0 n))
    (= (. ([] pr i) y) (+ ([] ws i) 5.0f32))
  )
  (call partial-rmw-xz-wide pw)
  (for (in i (..< 0 n))
    (let ox (. ([] pr i) x))
    (= (. ([] pr i) x) (* ox 3.0f32))
    (= (. ([] pr i) z) (+ ox 7.0f32))
  )
  (call raw-same-field-wide pw)
  (for (in i (..< 0 n))
    (= (. ([] pr i) x) (+ (. ([] pr i) y) 1.0f32))
    (= (. ([] pr i) y) (* (. ([] pr i) x) 2.0f32))
  )
  (call mixed-contig-strided-wide pw ws out-pw out-lw)
  (for (in i (..< 0 n))
    (let p ([] pr i))
    (let w ([] ws i))
    (let nx (* (. p x) w))
    (let ny (* (. p y) w))
    (let nz (* (. p z) w))
    (= ([] out-pr2 i) (call Vec3M nx ny nz))
    (= ([] out-lr i) (call sqrt (+ (+ (* nx nx) (* ny ny)) (* nz nz))))
  )
  (for (in i (..< 0 n))
    (if (not (call eqv3 ([] pw i) ([] pr i)))
      (return false)
    )
    (if (not (call eq32 ([] out-prw i) ([] out-prr i)))
      (return false)
    )
    (if (not (call eqv3 ([] out-pw i) ([] out-pr2 i)))
      (return false)
    )
    (if (not (call eq32 ([] out-lw i) ([] out-lr i)))
      (return false)
    )
  )
  (call fill-dup-zero-wide pw)
  (for (in i (..< 0 n))
    (if (not (call eqv3 ([] pw i) (call Vec3M 0.0f32 0.0f32 0.0f32)))
      (return false)
    )
  )
  (return true)
)

(main
  (let sizes (list 0 1 2 3 4 5 6 7 15 63 64 65 66 67))
  (let ok true)
  (for (in n sizes)
    (if (not (call test-mixed-size n))
      (= ok false)
    )
  )
  (print ok)
)
```

```stderr
```

```output
true
```

### Widened table tuple columns (strides 8, 12, 16) match scalar across Table and TableSpan

```brix warn
(import /core)
(import /core/intrinsics)
(import /core/lanes)
(import /core/table)

(type + Particle (is Struct)
  (prop + pos (tuple (: x F32) (: y F32)))
  (prop + vel (tuple (: vx F32) (: vy F32) (: vz F32)))
  (prop + meta (tuple (: a F32) (: b I32) (: c U32) (: d F32)))
  (prop + weight F32)
)

(fn-do _ step-particles-wide _
  (param t (of Table Particle))
  (param dt F32)
  (for-all (in r t)
    (let px (. r pos x))
    (let py (. r pos y))
    (let vx (. r vel vx))
    (let vy (. r vel vy))
    (let vz (. r vel vz))
    (let w (. r weight))
    (= (. r pos) (tuple (+ px (* vx dt)) (+ py (* vy dt))))
    (= (. r vel) (tuple (* vx 0.9f32) (* vy 0.9f32) (+ vz (* w dt))))
    (= (. r meta) (tuple (+ (. r meta a) w) (+ (. r meta b) 1i32) (/xor/ (. r meta c) 0x55u32) (- (. r meta d) dt)))
    (= (. r weight) (+ w 0.125f32))
  )
)

(fn-do _ step-span-partial-wide _
  (param s (of TableSpan Particle))
  (param dx F32)
  (for-all (in r s)
    (= (. r pos) (tuple (+ (. r pos x) dx) (. r pos y)))
    (= (. r vel) (tuple (. r vel vx) (. r vel vy) (* (. r vel vz) 2.0f32)))
  )
)

(fn-expr _ same32 Bool
  (param a F32)
  (param b F32)
  (== (call (of bits U32) a) (call (of bits U32) b))
)

(fn-do _ check-table-size Bool
  (param n Size)
  (let tw (call (of Table Particle) n))
  (let tr (call (of Table Particle) n))
  (for (in i (..< 0 n))
    (let px (* (as i F32) 0.5f32))
    (let py (* (as (- i 10) F32) 0.25f32))
    (let vx (* (as (+ (% i 5) 1) F32) 0.125f32))
    (let vy (* (as (- (% i 7) 3) F32) 0.25f32))
    (let vz (* (as (% i 11) F32) 0.5f32))
    (let w (+ (* (as (% i 4) F32) 0.25f32) 1.0f32))
    (let ma (* (as i F32) 0.125f32))
    (let mb (as i I32))
    (let mc (+ (as i U32) 100u32))
    (let md (* (as (- 30 i) F32) 0.5f32))
    (= (. ([] tw i) pos) (tuple px py))
    (= (. ([] tw i) vel) (tuple vx vy vz))
    (= (. ([] tw i) meta) (tuple ma mb mc md))
    (= (. ([] tw i) weight) w)
    (= (. ([] tr i) pos) (tuple px py))
    (= (. ([] tr i) vel) (tuple vx vy vz))
    (= (. ([] tr i) meta) (tuple ma mb mc md))
    (= (. ([] tr i) weight) w)
  )
  (call step-particles-wide tw 0.25f32)
  (for (in i (..< 0 n))
    (let r ([] tr i))
    (let px (. r pos x))
    (let py (. r pos y))
    (let vx (. r vel vx))
    (let vy (. r vel vy))
    (let vz (. r vel vz))
    (let w (. r weight))
    (= (. r pos) (tuple (+ px (* vx 0.25f32)) (+ py (* vy 0.25f32))))
    (= (. r vel) (tuple (* vx 0.9f32) (* vy 0.9f32) (+ vz (* w 0.25f32))))
    (= (. r meta) (tuple (+ (. r meta a) w) (+ (. r meta b) 1i32) (/xor/ (. r meta c) 0x55u32) (- (. r meta d) 0.25f32)))
    (= (. r weight) (+ w 0.125f32))
  )
  (if (>= n 7)
    (call step-span-partial-wide ([] tw (..< 2 (- n 1))) 3.5f32)
    (for (in i (..< 2 (- n 1)))
      (let r ([] tr i))
      (= (. r pos) (tuple (+ (. r pos x) 3.5f32) (. r pos y)))
      (= (. r vel) (tuple (. r vel vx) (. r vel vy) (* (. r vel vz) 2.0f32)))
    )
  )
  (for (in i (..< 0 n))
    (let a ([] tw i))
    (let b ([] tr i))
    (if (or (not (call same32 (. a pos x) (. b pos x))) (not (call same32 (. a pos y) (. b pos y))))
      (return false)
    )
    (if (or (not (call same32 (. a vel vx) (. b vel vx))) (not (call same32 (. a vel vy) (. b vel vy))) (not (call same32 (. a vel vz) (. b vel vz))))
      (return false)
    )
    (if (or (not (call same32 (. a meta a) (. b meta a))) (!= (. a meta b) (. b meta b)) (!= (. a meta c) (. b meta c)) (not (call same32 (. a meta d) (. b meta d))))
      (return false)
    )
    (if (not (call same32 (. a weight) (. b weight)))
      (return false)
    )
  )
  (return true)
)

(main
  (let sizes (list 0 1 2 3 4 5 6 7 63 64 65 66 67 68 69 70))
  (let ok true)
  (for (in n sizes)
    (if (not (call check-table-size n))
      (= ok false)
    )
  )
  (print ok)
)
```

```stderr
```

```output
true
```

### Widened partial struct RMW after intervening read preserves updated fields

```brix warn
(import /core)
(import /core/lanes)

(type + Vec3R (is Struct)
  (prop + x F32)
  (prop + y F32)
  (prop + z F32)
)

(fn-do _ rmw-intervening-contig-wide _
  (param pts (of Array Vec3R))
  (param weights (of Array F32))
  (for-all (in i (..< 0 (. pts length)))
    (= (. ([] pts i) x) (+ (. ([] pts i) x) 1.0f32))
    (= (. ([] pts i) y) ([] weights i))
  )
)

(fn-do _ rmw-intervening-contig-ref _
  (param pts (of Array Vec3R))
  (param weights (of Array F32))
  (for (in i (..< 0 (. pts length)))
    (= (. ([] pts i) x) (+ (. ([] pts i) x) 1.0f32))
    (= (. ([] pts i) y) ([] weights i))
  )
)

(fn-do _ rmw-intervening-strided-wide _
  (param pts (of Array Vec3R))
  (param other (of Array Vec3R))
  (for-all (in i (..< 0 (. pts length)))
    (= (. ([] pts i) x) (+ (. ([] pts i) x) 1.0f32))
    (= (. ([] pts i) y) (. ([] other i) x))
  )
)

(fn-do _ rmw-intervening-strided-ref _
  (param pts (of Array Vec3R))
  (param other (of Array Vec3R))
  (for (in i (..< 0 (. pts length)))
    (= (. ([] pts i) x) (+ (. ([] pts i) x) 1.0f32))
    (= (. ([] pts i) y) (. ([] other i) x))
  )
)

(fn-expr _ same-bits Bool
  (param a F32)
  (param b F32)
  (== (call (of bits U32) a) (call (of bits U32) b))
)

(fn-expr _ same-vec3 Bool
  (param a Vec3R)
  (param b Vec3R)
  (and (call same-bits (. a x) (. b x)) (and (call same-bits (. a y) (. b y)) (call same-bits (. a z) (. b z))))
)

(main
  (let n Size 5)
  (let pts-cw (call (of Array Vec3R) n))
  (let pts-cr (call (of Array Vec3R) n))
  (let weights (call (of Array F32) n))
  (let pts-sw (call (of Array Vec3R) n))
  (let pts-sr (call (of Array Vec3R) n))
  (let other (call (of Array Vec3R) n))
  (for (in i (..< 0 n))
    (let p (call Vec3R (+ (as i F32) 1.0f32) (+ (as i F32) 2.0f32) (+ (as i F32) 3.0f32)))
    (= ([] pts-cw i) p)
    (= ([] pts-cr i) p)
    (= ([] weights i) (+ (as i F32) 7.0f32))
    (= ([] pts-sw i) p)
    (= ([] pts-sr i) p)
    (= ([] other i) (call Vec3R (+ (* (as i F32) 10.0f32) 7.0f32) -1.0f32 -2.0f32))
  )
  (call rmw-intervening-contig-wide pts-cw weights)
  (call rmw-intervening-contig-ref pts-cr weights)
  (call rmw-intervening-strided-wide pts-sw other)
  (call rmw-intervening-strided-ref pts-sr other)
  (let ok-contig (call same-vec3 ([] pts-cw 0) (call Vec3R 2.0f32 7.0f32 3.0f32)))
  (let ok-strided (call same-vec3 ([] pts-sw 0) (call Vec3R 2.0f32 7.0f32 3.0f32)))
  (for (in i (..< 0 n))
    (if (not (call same-vec3 ([] pts-cw i) ([] pts-cr i)))
      (= ok-contig false)
    )
    (if (not (call same-vec3 ([] pts-sw i) ([] pts-sr i)))
      (= ok-strided false)
    )
  )
  (print (str ok-contig " " ok-strided))
)
```

```stderr
```

```output
true true
```
