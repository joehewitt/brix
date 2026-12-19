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
