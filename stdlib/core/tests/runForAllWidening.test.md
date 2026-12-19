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

### Widened float and integer reductions match eight-way scalar across lengths 0-17 and chunk boundaries

```brix warn
(import /core)
(import /core/intrinsics)
(import /core/lanes)

(fn-do _ dot-wide F32
  (param a (of Array F32))
  (param b (of Array F32))
  (param init F32)
  (let acc init)
  (for-all (in i (..< 0 (. a length)))
    (+= acc (* ([] a i) ([] b i)))
  )
  (return acc)
)

(fn-do _ dot-ref8 F32
  (param a (of Array F32))
  (param b (of Array F32))
  (param init F32)
  (let n (. a length))
  (if (== n 0)
    (return init)
  )
  (let lanes (call (of Array F32) 8))
  (= ([] lanes 0) init)
  (for (in k (..< 1 8))
    (= ([] lanes k) 0.0f32)
  )
  (for (in i (..< 0 n))
    (+= ([] lanes (% i 8)) (* ([] a i) ([] b i)))
  )
  (let p0 (+ ([] lanes 0) ([] lanes 1)))
  (let p1 (+ ([] lanes 2) ([] lanes 3)))
  (let p2 (+ ([] lanes 4) ([] lanes 5)))
  (let p3 (+ ([] lanes 6) ([] lanes 7)))
  (return (+ (+ p0 p1) (+ p2 p3)))
)

(fn-do _ sum-rhs-and-mul-wide (tuple F32 F32 F32)
  (param xs (of Array F32))
  (param init-sum F32)
  (param init-mul F32)
  (let s-lhs init-sum)
  (let s-rhs init-sum)
  (let prod init-mul)
  (for-all (in x xs)
    (+= s-lhs x)
    (= s-rhs (+ x s-rhs))
    (*= prod x)
  )
  (return (tuple s-lhs s-rhs prod))
)

(fn-do _ range-cast-sum-wide F32
  (param xs (of Array F32))
  (let total 0.25f32)
  (for-all (in idx (..< 0i32 (as (. xs length) I32)))
    (and-for (in x xs)
      (+= total (+ x (* (as idx F32) 0.125f32)))
    )
  )
  (return total)
)

(fn-do _ int-reds-wide (tuple I32 I32 U32 U32)
  (param xs (of Array I32))
  (param us (of Array U32))
  (let s 17i32)
  (let p 3i32)
  (let ba 0xffffffffu32)
  (let bo 0x00010000u32)
  (for-all (in i (..< 0 (. xs length)))
    (+= s ([] xs i))
    (*= p ([] xs i))
    (= ba (/and/ ba ([] us i)))
    (= bo (/or/ ([] us i) bo))
  )
  (return (tuple s p ba bo))
)

(fn-expr _ same-bits Bool
  (param a F32)
  (param b F32)
  (== (call (of bits U32) a) (call (of bits U32) b))
)

(fn-do _ check-red-size Bool
  (param n Size)
  (let a (call (of Array F32) n))
  (let b (call (of Array F32) n))
  (let m (call (of Array F32) n))
  (let is (call (of Array I32) n))
  (let us (call (of Array U32) n))
  (for (in i (..< 0 n))
    (= ([] a i) (* (as (- (% (* i 17) 31) 15) F32) 0.125f32))
    (= ([] b i) (* (as (- (% (* i 13) 29) 14) F32) 0.0625f32))
    (= ([] m i) (+ 0.875f32 (* (as (% i 7) F32) 0.03125f32)))
    (= ([] is i) (+ (as (% i 5) I32) 1i32))
    (= ([] us i) (/or/ (/lshift/ 1u32 (as (% i 16) U32)) 0xf0f00000u32))
  )
  (let dw (call dot-wide a b 0.5f32))
  (let dr (call dot-ref8 a b 0.5f32))
  (if (not (call same-bits dw dr))
    (return false)
  )
  (let (tuple sw-l sw-r pw) (call sum-rhs-and-mul-wide m 16777216.0f32 1.25f32))
  (let ref-sl 16777216.0f32)
  (let ref-sr 16777216.0f32)
  (let ref-p 1.25f32)
  (if (> n 0)
    (let lsl (call (of Array F32) 8))
    (let lsr (call (of Array F32) 8))
    (let lp (call (of Array F32) 8))
    (= ([] lsl 0) 16777216.0f32)
    (= ([] lsr 0) 16777216.0f32)
    (= ([] lp 0) 1.25f32)
    (for (in k (..< 1 8))
      (= ([] lsl k) 0.0f32)
      (= ([] lsr k) 0.0f32)
      (= ([] lp k) 1.0f32)
    )
    (for (in i (..< 0 n))
      (let lane (% i 8))
      (+= ([] lsl lane) ([] m i))
      (= ([] lsr lane) (+ ([] m i) ([] lsr lane)))
      (*= ([] lp lane) ([] m i))
    )
    (= ref-sl (+ (+ (+ ([] lsl 0) ([] lsl 1)) (+ ([] lsl 2) ([] lsl 3))) (+ (+ ([] lsl 4) ([] lsl 5)) (+ ([] lsl 6) ([] lsl 7)))))
    (= ref-sr (+ (+ (+ ([] lsr 0) ([] lsr 1)) (+ ([] lsr 2) ([] lsr 3))) (+ (+ ([] lsr 4) ([] lsr 5)) (+ ([] lsr 6) ([] lsr 7)))))
    (= ref-p (* (* (* ([] lp 0) ([] lp 1)) (* ([] lp 2) ([] lp 3))) (* (* ([] lp 4) ([] lp 5)) (* ([] lp 6) ([] lp 7)))))
  )
  (if (or (not (call same-bits sw-l ref-sl)) (not (call same-bits sw-r ref-sr)) (not (call same-bits pw ref-p)))
    (return false)
  )
  (let rcw (call range-cast-sum-wide a))
  (let rcr 0.25f32)
  (if (> n 0)
    (let lrc (call (of Array F32) 8))
    (= ([] lrc 0) 0.25f32)
    (for (in k (..< 1 8))
      (= ([] lrc k) 0.0f32)
    )
    (for (in i (..< 0 n))
      (+= ([] lrc (% i 8)) (+ ([] a i) (* (as (as i I32) F32) 0.125f32)))
    )
    (= rcr (+ (+ (+ ([] lrc 0) ([] lrc 1)) (+ ([] lrc 2) ([] lrc 3))) (+ (+ ([] lrc 4) ([] lrc 5)) (+ ([] lrc 6) ([] lrc 7)))))
  )
  (if (not (call same-bits rcw rcr))
    (return false)
  )
  (let (tuple isw ipw baw bow) (call int-reds-wide is us))
  (let isr 17i32)
  (let ipr 3i32)
  (let bar 0xffffffffu32)
  (let bor 0x00010000u32)
  (for (in i (..< 0 n))
    (+= isr ([] is i))
    (*= ipr ([] is i))
    (= bar (/and/ bar ([] us i)))
    (= bor (/or/ ([] us i) bor))
  )
  (if (or (!= isw isr) (!= ipw ipr) (!= baw bar) (!= bow bor))
    (return false)
  )
  (return true)
)

(main
  (let sizes (list 0 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 63 64 65 128 129))
  (let ok-sizes true)
  (for (in n sizes)
    (if (not (call check-red-size n))
      (= ok-sizes false)
    )
  )
  (let fa (call (of Array F32) 17))
  (let fb (call (of Array F32) 17))
  (let av (call (of bits F32) 0x3f800400u32))
  (let bv (call (of bits F32) 0x3f7ff800u32))
  (for (in i (..< 0 17))
    (= ([] fa i) av)
    (= ([] fb i) bv)
  )
  (let ok-no-fma (call same-bits (call dot-wide fa fb -1.0f32) (call dot-ref8 fa fb -1.0f32)))
  (let buf-a (call (of Array F32) 80))
  (let buf-b (call (of Array F32) 80))
  (for (in i (..< 0 80))
    (= ([] buf-a i) (* (as (- i 37) F32) 0.125f32))
    (= ([] buf-b i) (* (as (- 41 i) F32) 0.25f32))
  )
  (let ok-slices true)
  (for (in off (..< 1 4))
    (let got (call dot-wide ([] buf-a (..< off (+ off 67))) ([] buf-b (..< off (+ off 67))) 0.125f32))
    (let ref (call dot-ref8 ([] buf-a (..< off (+ off 67))) ([] buf-b (..< off (+ off 67))) 0.125f32))
    (if (not (call same-bits got ref))
      (= ok-slices false)
    )
  )
  (print (str ok-sizes " " ok-no-fma " " ok-slices))
)
```

```stderr
```

```output
true true true
```

### Widened min and max reductions preserve NaN, negative zero, infinity, and left-broadcast order

```brix warn
(import /core)
(import /core/intrinsics)
(import /core/lanes)

(type + Vec3R (is Struct)
  (prop + x F32)
  (prop + y F32)
  (prop + z F32)
)

(fn-do _ bounds-wide (tuple Vec3R Vec3R)
  (param pts (of Array Vec3R))
  (param init-lo Vec3R)
  (param init-hi Vec3R)
  (let min-x (. init-lo x))
  (let min-y (. init-lo y))
  (let min-z (. init-lo z))
  (let max-x (. init-hi x))
  (let max-y (. init-hi y))
  (let max-z (. init-hi z))
  (for-all (in i (..< 0 (. pts length)))
    (let p ([] pts i))
    (let x (. p x))
    (let y (. p y))
    (let z (. p z))
    (= min-x (call min min-x x))
    (= min-y (call min min-y y))
    (= min-z (call min min-z z))
    (= max-x (call max max-x x))
    (= max-y (call max max-y y))
    (= max-z (call max max-z z))
  )
  (return (tuple (call Vec3R min-x min-y min-z) (call Vec3R max-x max-y max-z)))
)

(fn-do _ minmax-wide (tuple F32 F32)
  (param xs (of Array F32))
  (param init-min F32)
  (param init-max F32)
  (let lo init-min)
  (let hi init-max)
  (for-all (in x xs)
    (= lo (call min lo x))
    (= hi (call max hi x))
  )
  (return (tuple lo hi))
)

(fn-do _ left-broadcast-red F32
  (param coeffs F32x4)
  (param xs (of Array F32))
  (let acc 0.0f32)
  (for-all (in i (..< 0 (. xs length)))
    (+= acc (* (. coeffs y) ([] xs i)))
  )
  (return acc)
)

(fn-expr _ same-bits Bool
  (param a F32)
  (param b F32)
  (== (call (of bits U32) a) (call (of bits U32) b))
)

(fn-expr _ c8-min F32
  (param l (of Array F32))
  (call min
    (call min (call min ([] l 0) ([] l 1)) (call min ([] l 2) ([] l 3)))
    (call min (call min ([] l 4) ([] l 5)) (call min ([] l 6) ([] l 7)))
  )
)

(fn-expr _ c8-max F32
  (param l (of Array F32))
  (call max
    (call max (call max ([] l 0) ([] l 1)) (call max ([] l 2) ([] l 3)))
    (call max (call max ([] l 4) ([] l 5)) (call max ([] l 6) ([] l 7)))
  )
)

(fn-do _ minmax-ref8 (tuple F32 F32)
  (param xs (of Array F32))
  (param init-min F32)
  (param init-max F32)
  (let n (. xs length))
  (if (== n 0)
    (return (tuple init-min init-max))
  )
  (let lmin (call (of Array F32) 8))
  (let lmax (call (of Array F32) 8))
  (for (in k (..< 0 8))
    (= ([] lmin k) init-min)
    (= ([] lmax k) init-max)
  )
  (for (in i (..< 0 n))
    (let lane (% i 8))
    (= ([] lmin lane) (call min ([] lmin lane) ([] xs i)))
    (= ([] lmax lane) (call max ([] lmax lane) ([] xs i)))
  )
  (return (tuple (call c8-min lmin) (call c8-max lmax)))
)

(fn-do _ check-bounds-size Bool
  (param n Size)
  (let pts (call (of Array Vec3R) n))
  (let xs (call (of Array F32) n))
  (let ys (call (of Array F32) n))
  (let zs (call (of Array F32) n))
  (for (in i (..< 0 n))
    (let x (* (as (- (% (+ (* i 13) 7) 101) 50) F32) 0.125f32))
    (let y (* (as (- (% (+ (* i 29) 11) 103) 51) F32) 0.0625f32))
    (let z (* (as (- (% (+ (* i 43) 17) 107) 53) F32) 0.25f32))
    (= ([] pts i) (call Vec3R x y z))
    (= ([] xs i) x)
    (= ([] ys i) y)
    (= ([] zs i) z)
  )
  (let ilo (call Vec3R 1.0f32 2.0f32 3.0f32))
  (let ihi (call Vec3R -1.0f32 -2.0f32 -3.0f32))
  (let (tuple lo hi) (call bounds-wide pts ilo ihi))
  (let (tuple rminx rmaxx) (call minmax-ref8 xs 1.0f32 -1.0f32))
  (let (tuple rminy rmaxy) (call minmax-ref8 ys 2.0f32 -2.0f32))
  (let (tuple rminz rmaxz) (call minmax-ref8 zs 3.0f32 -3.0f32))
  (return
    (and
      (call same-bits (. lo x) rminx)
      (call same-bits (. lo y) rminy)
      (call same-bits (. lo z) rminz)
      (call same-bits (. hi x) rmaxx)
      (call same-bits (. hi y) rmaxy)
      (call same-bits (. hi z) rmaxz)
    )
  )
)

(main
  (let sizes (list 0 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 63 64 65 129))
  (let ok-bounds true)
  (for (in n sizes)
    (if (not (call check-bounds-size n))
      (= ok-bounds false)
    )
  )
  (let pos-zero 0.0f32)
  (let neg-zero (call (of bits F32) 0x80000000u32))
  (let pos-inf (call (of bits F32) 0x7f800000u32))
  (let neg-inf (call (of bits F32) 0xff800000u32))
  (let qnan1 (call (of bits F32) 0x7fc00123u32))
  (let qnan2 (call (of bits F32) 0x7fc00456u32))
  (let empty (call (of Array F32) 0))
  (let (tuple e-min e-max) (call minmax-wide empty neg-zero neg-zero))
  (let ok-empty (and (== (call (of bits U32) e-min) 0x80000000u32) (== (call (of bits U32) e-max) 0x80000000u32)))
  (let ok-edges true)
  (for (in pos (list 0 1 3 4 7 8 11 12 15 16 63 64 65 128))
    (let arr-z (call (of Array F32) 129))
    (let arr-nz (call (of Array F32) 129))
    (let arr-nan (call (of Array F32) 129))
    (let arr-inf (call (of Array F32) 129))
    (for (in i (..< 0 129))
      (= ([] arr-z i) (if-expr (== i pos) neg-zero pos-zero))
      (= ([] arr-nz i) (if-expr (== i pos) pos-zero neg-zero))
      (= ([] arr-nan i) (if-expr (== i pos) qnan1 (* (as (- i 64) F32) 0.5f32)))
      (= ([] arr-inf i) (if-expr (== i pos) neg-inf (if-expr (== i (% (+ pos 5) 129)) pos-inf (as (- i 64) F32))))
    )
    (let (tuple z-lo _) (call minmax-wide arr-z pos-zero neg-zero))
    (let (tuple _ nz-hi) (call minmax-wide arr-nz pos-zero neg-zero))
    (if (or (!= (call (of bits U32) z-lo) 0x80000000u32) (!= (call (of bits U32) nz-hi) 0x00000000u32))
      (= ok-edges false)
    )
    (let (tuple nan-lo nan-hi) (call minmax-wide arr-nan 5.0f32 -5.0f32))
    (let (tuple rnan-lo rnan-hi) (call minmax-ref8 arr-nan 5.0f32 -5.0f32))
    (if (or (== nan-lo nan-lo) (== nan-hi nan-hi) (not (call same-bits nan-lo rnan-lo)) (not (call same-bits nan-hi rnan-hi)))
      (= ok-edges false)
    )
    (let (tuple inf-lo inf-hi) (call minmax-wide arr-inf 0.0f32 0.0f32))
    (if (or (!= (call (of bits U32) inf-lo) 0xff800000u32) (!= (call (of bits U32) inf-hi) 0x7f800000u32))
      (= ok-edges false)
    )
  )
  (let init-arr (call (of Array F32) 19))
  (for (in i (..< 0 19))
    (= ([] init-arr i) (as i F32))
  )
  (let (tuple in-lo in-hi) (call minmax-wide init-arr qnan2 qnan2))
  (if (or (== in-lo in-lo) (== in-hi in-hi))
    (= ok-edges false)
  )
  (let bc-xs (call (of Array F32) 17))
  (for (in i (..< 0 17))
    (= ([] bc-xs i) qnan2)
  )
  (let coeffs (call F32x4 1.0f32 qnan1 2.0f32 3.0f32))
  (let ok-lbc (== (call (of bits U32) (call left-broadcast-red coeffs bc-xs)) 0x7fc00123u32))
  (print (str ok-bounds " " ok-empty " " ok-edges " " ok-lbc))
)
```

```stderr
```

```output
true true true true
```

### Widened mixed reductions alongside contiguous and strided writes match scalar

```brix warn
(import /core)
(import /core/intrinsics)
(import /core/lanes)

(type + Vec3W (is Struct)
  (prop + x F32)
  (prop + y F32)
  (prop + z F32)
)

(fn-do _ write-and-reduce-contig (tuple F32 I32)
  (param a (of Array F32))
  (param b (of Array I32))
  (param out (of Array F32))
  (param scale F32)
  (let sf 0.25f32)
  (let si 5i32)
  (for-all (in i (..< 0 (. a length)))
    (let v (* ([] a i) scale))
    (= ([] out i) (+ v 1.0f32))
    (+= sf v)
    (+= sf 0.5f32)
    (+= si ([] b i))
  )
  (return (tuple sf si))
)

(fn-do _ write-and-reduce-strided (tuple F32 Vec3W Vec3W)
  (param src (of Array Vec3W))
  (param dst (of Array Vec3W))
  (param gain F32)
  (let sum-sq 0.0f32)
  (let min-x 1000.0f32)
  (let min-y 1000.0f32)
  (let min-z 1000.0f32)
  (let max-x -1000.0f32)
  (let max-y -1000.0f32)
  (let max-z -1000.0f32)
  (for-all (in i (..< 0 (. src length)))
    (let p ([] src i))
    (let nx (* (. p x) gain))
    (let ny (* (. p y) gain))
    (let nz (* (. p z) gain))
    (= ([] dst i) (call Vec3W nx ny nz))
    (+= sum-sq (+ (+ (* nx nx) (* ny ny)) (* nz nz)))
    (= min-x (call min min-x nx))
    (= min-y (call min min-y ny))
    (= min-z (call min min-z nz))
    (= max-x (call max max-x nx))
    (= max-y (call max max-y ny))
    (= max-z (call max max-z nz))
  )
  (return (tuple sum-sq (call Vec3W min-x min-y min-z) (call Vec3W max-x max-y max-z)))
)

(fn-expr _ same32 Bool
  (param a F32)
  (param b F32)
  (== (call (of bits U32) a) (call (of bits U32) b))
)

(fn-do _ check-mixed-size Bool
  (param n Size)
  (let a (call (of Array F32) n))
  (let b (call (of Array I32) n))
  (let out-w (call (of Array F32) n))
  (let out-r (call (of Array F32) n))
  (let src (call (of Array Vec3W) n))
  (let dst-w (call (of Array Vec3W) n))
  (let dst-r (call (of Array Vec3W) n))
  (for (in i (..< 0 n))
    (= ([] a i) (* (as (- (% (* i 11) 23) 11) F32) 0.25f32))
    (= ([] b i) (- (as (% (* i 7) 19) I32) 9i32))
    (= ([] src i) (call Vec3W (* (as (- i 20) F32) 0.125f32) (* (as (% i 13) F32) 0.25f32) (* (as (- 15 (% i 17)) F32) 0.5f32)))
  )
  (let (tuple sfw siw) (call write-and-reduce-contig a b out-w 1.5f32))
  (let sfr 0.25f32)
  (let sir 5i32)
  (if (> n 0)
    (let lf (call (of Array F32) 8))
    (= ([] lf 0) 0.25f32)
    (for (in k (..< 1 8))
      (= ([] lf k) 0.0f32)
    )
    (for (in i (..< 0 n))
      (let v (* ([] a i) 1.5f32))
      (= ([] out-r i) (+ v 1.0f32))
      (+= ([] lf (% i 8)) v)
      (+= ([] lf (% i 8)) 0.5f32)
      (+= sir ([] b i))
    )
    (= sfr (+ (+ (+ ([] lf 0) ([] lf 1)) (+ ([] lf 2) ([] lf 3))) (+ (+ ([] lf 4) ([] lf 5)) (+ ([] lf 6) ([] lf 7)))))
  )
  (if (or (not (call same32 sfw sfr)) (!= siw sir))
    (return false)
  )
  (for (in i (..< 0 n))
    (if (not (call same32 ([] out-w i) ([] out-r i)))
      (return false)
    )
  )
  (let (tuple sqw low hiw) (call write-and-reduce-strided src dst-w 0.5f32))
  (let sqr 0.0f32)
  (let rminx 1000.0f32)
  (let rminy 1000.0f32)
  (let rminz 1000.0f32)
  (let rmaxx -1000.0f32)
  (let rmaxy -1000.0f32)
  (let rmaxz -1000.0f32)
  (if (> n 0)
    (let lsq (call (of Array F32) 8))
    (for (in k (..< 0 8))
      (= ([] lsq k) 0.0f32)
    )
    (for (in i (..< 0 n))
      (let p ([] src i))
      (let nx (* (. p x) 0.5f32))
      (let ny (* (. p y) 0.5f32))
      (let nz (* (. p z) 0.5f32))
      (= ([] dst-r i) (call Vec3W nx ny nz))
      (+= ([] lsq (% i 8)) (+ (+ (* nx nx) (* ny ny)) (* nz nz)))
      (= rminx (call min rminx nx))
      (= rminy (call min rminy ny))
      (= rminz (call min rminz nz))
      (= rmaxx (call max rmaxx nx))
      (= rmaxy (call max rmaxy ny))
      (= rmaxz (call max rmaxz nz))
    )
    (= sqr (+ (+ (+ ([] lsq 0) ([] lsq 1)) (+ ([] lsq 2) ([] lsq 3))) (+ (+ ([] lsq 4) ([] lsq 5)) (+ ([] lsq 6) ([] lsq 7)))))
  )
  (if (or (not (call same32 sqw sqr)) (not (call same32 (. low x) rminx)) (not (call same32 (. low y) rminy)) (not (call same32 (. low z) rminz)) (not (call same32 (. hiw x) rmaxx)) (not (call same32 (. hiw y) rmaxy)) (not (call same32 (. hiw z) rmaxz)))
    (return false)
  )
  (for (in i (..< 0 n))
    (let aw ([] dst-w i))
    (let ar ([] dst-r i))
    (if (or (not (call same32 (. aw x) (. ar x))) (not (call same32 (. aw y) (. ar y))) (not (call same32 (. aw z) (. ar z))))
      (return false)
    )
  )
  (return true)
)

(main
  (let sizes (list 0 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 63 64 65 129))
  (let ok true)
  (for (in n sizes)
    (if (not (call check-mixed-size n))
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

### Widened NaN, -0/+0, and integer compares preserve exact scalar semantics

```brix warn
(import /core)
(import /core/intrinsics)
(import /core/lanes)

(fn-do _ cmp-float-wide _
  (param a (of Array F32))
  (param b (of Array F32))
  (param out-ord (of Array F32))
  (param out-not (of Array F32))
  (param out-zero (of Array F32))
  (for-all (in i (..< 0 (. a length)))
    (let x ([] a i))
    (let y ([] b i))
    (let r0 (if-expr (== x y) 1.0f32 0.0f32))
    (let r1 (if-expr (!= x y) 2.0f32 0.0f32))
    (let r2 (if-expr (< x y) 4.0f32 0.0f32))
    (let r3 (if-expr (<= x y) 8.0f32 0.0f32))
    (let r4 (if-expr (> x y) 16.0f32 0.0f32))
    (let r5 (if-expr (>= x y) 32.0f32 0.0f32))
    (= ([] out-ord i) (+ (+ (+ r0 r1) (+ r2 r3)) (+ r4 r5)))
    (let n0 (if-expr (not (== x y)) 1.0f32 0.0f32))
    (let n1 (if-expr (not (!= x y)) 2.0f32 0.0f32))
    (let n2 (if-expr (not (< x y)) 4.0f32 0.0f32))
    (let n3 (if-expr (not (<= x y)) 8.0f32 0.0f32))
    (let n4 (if-expr (not (> x y)) 16.0f32 0.0f32))
    (let n5 (if-expr (not (>= x y)) 32.0f32 0.0f32))
    (= ([] out-not i) (+ (+ (+ n0 n1) (+ n2 n3)) (+ n4 n5)))
    (let zsel (if-expr (== x 0.0f32) x (if-expr (> x -0.0f32) y (if-expr (<= x 0.0f32) x y))))
    (= ([] out-zero i) zsel)
  )
)

(fn-do _ cmp-float-ref _
  (param a (of Array F32))
  (param b (of Array F32))
  (param out-ord (of Array F32))
  (param out-not (of Array F32))
  (param out-zero (of Array F32))
  (for (in i (..< 0 (. a length)))
    (let x ([] a i))
    (let y ([] b i))
    (let r0 (if-expr (== x y) 1.0f32 0.0f32))
    (let r1 (if-expr (!= x y) 2.0f32 0.0f32))
    (let r2 (if-expr (< x y) 4.0f32 0.0f32))
    (let r3 (if-expr (<= x y) 8.0f32 0.0f32))
    (let r4 (if-expr (> x y) 16.0f32 0.0f32))
    (let r5 (if-expr (>= x y) 32.0f32 0.0f32))
    (= ([] out-ord i) (+ (+ (+ r0 r1) (+ r2 r3)) (+ r4 r5)))
    (let n0 (if-expr (not (== x y)) 1.0f32 0.0f32))
    (let n1 (if-expr (not (!= x y)) 2.0f32 0.0f32))
    (let n2 (if-expr (not (< x y)) 4.0f32 0.0f32))
    (let n3 (if-expr (not (<= x y)) 8.0f32 0.0f32))
    (let n4 (if-expr (not (> x y)) 16.0f32 0.0f32))
    (let n5 (if-expr (not (>= x y)) 32.0f32 0.0f32))
    (= ([] out-not i) (+ (+ (+ n0 n1) (+ n2 n3)) (+ n4 n5)))
    (let zsel (if-expr (== x 0.0f32) x (if-expr (> x -0.0f32) y (if-expr (<= x 0.0f32) x y))))
    (= ([] out-zero i) zsel)
  )
)

(fn-do _ cmp-int-wide _
  (param si (of Array I32))
  (param sj (of Array I32))
  (param ui (of Array U32))
  (param uj (of Array U32))
  (param out-s (of Array I32))
  (param out-u (of Array U32))
  (for-all (in i (..< 0 (. si length)))
    (let a ([] si i))
    (let b ([] sj i))
    (let sm
      (/or/
        (if-expr (== a b) 1i32 0i32)
        (/or/
          (if-expr (!= a b) 2i32 0i32)
          (/or/
            (if-expr (< a b) 4i32 0i32)
            (/or/
              (if-expr (<= a b) 8i32 0i32)
              (/or/
                (if-expr (> a b) 16i32 0i32)
                (/or/
                  (if-expr (>= a b) 32i32 0i32)
                  (/or/
                    (if-expr (> a 0i32) 64i32 0i32)
                    (if-expr (== a 0i32) 128i32 0i32)
                  )
                )
              )
            )
          )
        )
      )
    )
    (= ([] out-s i) sm)
    (let p ([] ui i))
    (let q ([] uj i))
    (let um
      (/or/
        (if-expr (== p q) 1u32 0u32)
        (/or/
          (if-expr (!= p q) 2u32 0u32)
          (/or/
            (if-expr (< p q) 4u32 0u32)
            (/or/
              (if-expr (<= p q) 8u32 0u32)
              (/or/
                (if-expr (> p q) 16u32 0u32)
                (/or/
                  (if-expr (>= p q) 32u32 0u32)
                  (if-expr (== p 0u32) 64u32 0u32)
                )
              )
            )
          )
        )
      )
    )
    (= ([] out-u i) um)
  )
)

(fn-do _ cmp-int-ref _
  (param si (of Array I32))
  (param sj (of Array I32))
  (param ui (of Array U32))
  (param uj (of Array U32))
  (param out-s (of Array I32))
  (param out-u (of Array U32))
  (for (in i (..< 0 (. si length)))
    (let a ([] si i))
    (let b ([] sj i))
    (let sm
      (/or/
        (if-expr (== a b) 1i32 0i32)
        (/or/
          (if-expr (!= a b) 2i32 0i32)
          (/or/
            (if-expr (< a b) 4i32 0i32)
            (/or/
              (if-expr (<= a b) 8i32 0i32)
              (/or/
                (if-expr (> a b) 16i32 0i32)
                (/or/
                  (if-expr (>= a b) 32i32 0i32)
                  (/or/
                    (if-expr (> a 0i32) 64i32 0i32)
                    (if-expr (== a 0i32) 128i32 0i32)
                  )
                )
              )
            )
          )
        )
      )
    )
    (= ([] out-s i) sm)
    (let p ([] ui i))
    (let q ([] uj i))
    (let um
      (/or/
        (if-expr (== p q) 1u32 0u32)
        (/or/
          (if-expr (!= p q) 2u32 0u32)
          (/or/
            (if-expr (< p q) 4u32 0u32)
            (/or/
              (if-expr (<= p q) 8u32 0u32)
              (/or/
                (if-expr (> p q) 16u32 0u32)
                (/or/
                  (if-expr (>= p q) 32u32 0u32)
                  (if-expr (== p 0u32) 64u32 0u32)
                )
              )
            )
          )
        )
      )
    )
    (= ([] out-u i) um)
  )
)

(fn-expr _ same-bits Bool
  (param a F32)
  (param b F32)
  (== (call (of bits U32) a) (call (of bits U32) b))
)

(fn-do _ check-cmp-size Bool
  (param n Size)
  (let neg-zero (call (of bits F32) 0x80000000u32))
  (let pos-zero 0.0f32)
  (let nan1 (call (of bits F32) 0x7fc00001u32))
  (let nan2 (call (of bits F32) 0xffc00002u32))
  (let pos-inf (call (of bits F32) 0x7f800000u32))
  (let neg-inf (call (of bits F32) 0xff800000u32))
  (let fvals (list neg-zero pos-zero nan1 nan2 -3.5f32 3.5f32 pos-inf neg-inf -0.25f32 0.25f32))
  (let svals (list -2147483648i32 -1i32 0i32 1i32 2147483647i32 -42i32 42i32))
  (let uvals (list 0u32 1u32 0x7fffffffu32 0x80000000u32 0xffffffffu32 17u32 99u32))
  (let a (call (of Array F32) n))
  (let b (call (of Array F32) n))
  (let si (call (of Array I32) n))
  (let sj (call (of Array I32) n))
  (let ui (call (of Array U32) n))
  (let uj (call (of Array U32) n))
  (for (in i (..< 0 n))
    (= ([] a i) ([] fvals (% i (. fvals length))))
    (= ([] b i) ([] fvals (% (+ (* i 3) 1) (. fvals length))))
    (= ([] si i) ([] svals (% i (. svals length))))
    (= ([] sj i) ([] svals (% (+ (* i 2) 1) (. svals length))))
    (= ([] ui i) ([] uvals (% i (. uvals length))))
    (= ([] uj i) ([] uvals (% (+ (* i 3) 2) (. uvals length))))
  )
  (let ow (call (of Array F32) n))
  (let nw (call (of Array F32) n))
  (let zw (call (of Array F32) n))
  (let orf (call (of Array F32) n))
  (let nrf (call (of Array F32) n))
  (let zrf (call (of Array F32) n))
  (call cmp-float-wide a b ow nw zw)
  (call cmp-float-ref a b orf nrf zrf)
  (let sw (call (of Array I32) n))
  (let uw (call (of Array U32) n))
  (let sr (call (of Array I32) n))
  (let ur (call (of Array U32) n))
  (call cmp-int-wide si sj ui uj sw uw)
  (call cmp-int-ref si sj ui uj sr ur)
  (for (in i (..< 0 n))
    (if (or (not (call same-bits ([] ow i) ([] orf i))) (not (call same-bits ([] nw i) ([] nrf i))) (not (call same-bits ([] zw i) ([] zrf i))) (!= ([] sw i) ([] sr i)) (!= ([] uw i) ([] ur i)))
      (return false)
    )
  )
  (return true)
)

(main
  (let sizes (list 0 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 63 64 65 129))
  (let ok true)
  (for (in n sizes)
    (if (not (call check-cmp-size n))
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

### Widened nested conditionals and mask locals match scalar across lengths

```brix warn
(import /core)
(import /core/intrinsics)
(import /core/lanes)

(fn-do _ nested-cond-wide _
  (param xs (of Array F32))
  (param ys (of Array F32))
  (param out (of Array F32))
  (param allow-neg Bool)
  (for-all (in i (..< 0 (. xs length)))
    (let x ([] xs i))
    (let y ([] ys i))
    (let active false)
    (if (and (> x -2.0f32) (not (> y 4.0f32)))
      (= active true)
    )
    (if (or active (< x -8.0f32))
      (if (> x 0.0f32)
        (if (> y 0.0f32)
          (= ([] out i) (+ (* x 2.0f32) y))
          (else
            (= ([] out i) (- x y))
          )
        )
        (else-if (< x -4.0f32)
          (if allow-neg
            (= ([] out i) (* x -0.5f32))
          )
        )
        (else
          (= ([] out i) (+ x 10.0f32))
        )
      )
    )
  )
)

(fn-do _ nested-cond-ref _
  (param xs (of Array F32))
  (param ys (of Array F32))
  (param out (of Array F32))
  (param allow-neg Bool)
  (for (in i (..< 0 (. xs length)))
    (let x ([] xs i))
    (let y ([] ys i))
    (let active false)
    (if (and (> x -2.0f32) (not (> y 4.0f32)))
      (= active true)
    )
    (if (or active (< x -8.0f32))
      (if (> x 0.0f32)
        (if (> y 0.0f32)
          (= ([] out i) (+ (* x 2.0f32) y))
          (else
            (= ([] out i) (- x y))
          )
        )
        (else-if (< x -4.0f32)
          (if allow-neg
            (= ([] out i) (* x -0.5f32))
          )
        )
        (else
          (= ([] out i) (+ x 10.0f32))
        )
      )
    )
  )
)

(fn-expr _ same-bits Bool
  (param a F32)
  (param b F32)
  (== (call (of bits U32) a) (call (of bits U32) b))
)

(fn-do _ check-nested-size Bool
  (param n Size)
  (let xs (call (of Array F32) n))
  (let ys (call (of Array F32) n))
  (let ow0 (call (of Array F32) n))
  (let or0 (call (of Array F32) n))
  (let ow1 (call (of Array F32) n))
  (let or1 (call (of Array F32) n))
  (let nan-v (call (of bits F32) 0x7fc00005u32))
  (for (in i (..< 0 n))
    (let xv (if-expr (== (% i 19) 0) nan-v (* (as (- (% (* i 7) 25) 12) F32) 0.75f32)))
    (let yv (if-expr (== (% i 23) 0) nan-v (* (as (- (% (* i 11) 17) 6) F32) 0.75f32)))
    (= ([] xs i) xv)
    (= ([] ys i) yv)
    (let sent (+ 99.0f32 (* (as i F32) 0.125f32)))
    (= ([] ow0 i) sent)
    (= ([] or0 i) sent)
    (= ([] ow1 i) sent)
    (= ([] or1 i) sent)
  )
  (call nested-cond-wide xs ys ow0 false)
  (call nested-cond-ref xs ys or0 false)
  (call nested-cond-wide xs ys ow1 true)
  (call nested-cond-ref xs ys or1 true)
  (for (in i (..< 0 n))
    (if (or (not (call same-bits ([] ow0 i) ([] or0 i))) (not (call same-bits ([] ow1 i) ([] or1 i))))
      (return false)
    )
  )
  (return true)
)

(main
  (let sizes (list 0 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 63 64 65 129))
  (let ok true)
  (for (in n sizes)
    (if (not (call check-nested-size n))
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

### Widened conditional stores over strided struct fields with partial RMW and killed-mask reload

```brix warn
(import /core)
(import /core/intrinsics)
(import /core/lanes)

(type + Vec3M (is Struct)
  (prop + x F32)
  (prop + y F32)
  (prop + z F32)
)

(type + QuadM (is Struct)
  (prop + a F32)
  (prop + b I32)
  (prop + c U32)
  (prop + d F32)
)

(fn-do _ cond-vec3-rmw-wide _
  (param pts (of Array Vec3M))
  (for-all (in i (..< 0 (. pts length)))
    (let x (. ([] pts i) x))
    (if (> x 0.0f32)
      (= (. ([] pts i) x) (+ (* x 2.0f32) 1.0f32))
    )
    (let x2 (. ([] pts i) x))
    (let y (. ([] pts i) y))
    (if (< y 0.0f32)
      (= (. ([] pts i) y) (+ y x2))
    )
  )
)

(fn-do _ cond-vec3-rmw-ref _
  (param pts (of Array Vec3M))
  (for (in i (..< 0 (. pts length)))
    (let x (. ([] pts i) x))
    (if (> x 0.0f32)
      (= (. ([] pts i) x) (+ (* x 2.0f32) 1.0f32))
    )
    (let x2 (. ([] pts i) x))
    (let y (. ([] pts i) y))
    (if (< y 0.0f32)
      (= (. ([] pts i) y) (+ y x2))
    )
  )
)

(fn-do _ cond-quad-rmw-wide _
  (param qs (of Array QuadM))
  (for-all (in i (..< 0 (. qs length)))
    (let q ([] qs i))
    (if (> (. q b) 0i32)
      (= (. ([] qs i) a) (+ (. q a) (. q d)))
      (= (. ([] qs i) c) (/xor/ (. q c) 0x55aa55aau32))
    )
  )
)

(fn-do _ cond-quad-rmw-ref _
  (param qs (of Array QuadM))
  (for (in i (..< 0 (. qs length)))
    (let q ([] qs i))
    (if (> (. q b) 0i32)
      (= (. ([] qs i) a) (+ (. q a) (. q d)))
      (= (. ([] qs i) c) (/xor/ (. q c) 0x55aa55aau32))
    )
  )
)

(fn-expr _ same-bits Bool
  (param a F32)
  (param b F32)
  (== (call (of bits U32) a) (call (of bits U32) b))
)

(fn-do _ check-strided-cond-size Bool
  (param n Size)
  (let v3-w (call (of Array Vec3M) n))
  (let v3-r (call (of Array Vec3M) n))
  (let q-w (call (of Array QuadM) n))
  (let q-r (call (of Array QuadM) n))
  (for (in i (..< 0 n))
    (let x (* (as (- (% (* i 7) 15) 7) F32) 0.5f32))
    (let y (* (as (- (% (* i 5) 13) 6) F32) 0.25f32))
    (let z (+ 100.0f32 (* (as i F32) 0.125f32)))
    (= ([] v3-w i) (call Vec3M x y z))
    (= ([] v3-r i) (call Vec3M x y z))
    (let qb (- (as (% (* i 9) 11) I32) 5i32))
    (let qc (+ (* (as i U32) 131u32) 7u32))
    (= ([] q-w i) (call QuadM x qb qc z))
    (= ([] q-r i) (call QuadM x qb qc z))
  )
  (call cond-vec3-rmw-wide v3-w)
  (call cond-vec3-rmw-ref v3-r)
  (call cond-quad-rmw-wide q-w)
  (call cond-quad-rmw-ref q-r)
  (for (in i (..< 0 n))
    (let aw ([] v3-w i))
    (let ar ([] v3-r i))
    (if (or (not (call same-bits (. aw x) (. ar x))) (not (call same-bits (. aw y) (. ar y))) (not (call same-bits (. aw z) (. ar z))))
      (return false)
    )
    (let qw ([] q-w i))
    (let qr ([] q-r i))
    (if (or (not (call same-bits (. qw a) (. qr a))) (!= (. qw b) (. qr b)) (!= (. qw c) (. qr c)) (not (call same-bits (. qw d) (. qr d))))
      (return false)
    )
  )
  (return true)
)

(main
  (let sizes (list 0 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 63 64 65 129))
  (let ok true)
  (for (in n sizes)
    (if (not (call check-strided-cond-size n))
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

### Widened masked float and integer reductions are bit-exact with scalar paths

```brix warn
(import /core)
(import /core/intrinsics)
(import /core/lanes)

(fn-do _ masked-float-reds-wide (tuple F32 F32 F32 F32 F32 F32)
  (param xs (of Array F32))
  (param ys (of Array F32))
  (param init-sum F32)
  (let sum-pos init-sum)
  (let sum-cont init-sum)
  (let sum-ifelse init-sum)
  (let prod 1.0f32)
  (let lo 1000.0f32)
  (let hi -1000.0f32)
  (for-all (in i (..< 0 (. xs length)))
    (let x ([] xs i))
    (let y ([] ys i))
    (if (> x 0.0f32)
      (+= sum-pos x)
    )
    (if (> x 0.0f32)
      (+= sum-ifelse x)
      (else
        (+= sum-ifelse y)
      )
    )
    (if (and (!= x 0.0f32) (< x 3.0f32))
      (*= prod (+ 1.0f32 (* x 0.0625f32)))
    )
    (if (> y -2.0f32)
      (= lo (call min lo y))
    )
    (if (< y 2.0f32)
      (= hi (call max hi y))
    )
    (if (<= x 0.0f32)
      (continue)
    )
    (+= sum-cont x)
  )
  (return (tuple sum-pos sum-cont sum-ifelse prod lo hi))
)

(fn-do _ masked-int-reds-wide (tuple I32 I32 I32 I32 U32 U32)
  (param xs (of Array I32))
  (param us (of Array U32))
  (let sum-pos 7i32)
  (let sum-neg 3i32)
  (let cnt 0i32)
  (let prod 1i32)
  (let bor 0u32)
  (let band 0xffffffffu32)
  (for-all (in i (..< 0 (. xs length)))
    (let x ([] xs i))
    (let u ([] us i))
    (if (> x 0i32)
      (+= sum-pos x)
      (+= cnt 1i32)
    )
    (if (not (> x 0i32))
      (+= sum-neg x)
      (= bor (/or/ bor u))
    )
    (if (> x 2i32)
      (*= prod (+ (/and/ x 3i32) 1i32))
      (= band (/and/ band u))
    )
  )
  (return (tuple sum-pos sum-neg cnt prod bor band))
)

(fn-expr _ same-bits Bool
  (param a F32)
  (param b F32)
  (== (call (of bits U32) a) (call (of bits U32) b))
)

(fn-do _ check-masked-red-size Bool
  (param n Size)
  (param include-nan Bool)
  (param init-sum F32)
  (let xs (call (of Array F32) n))
  (let ys (call (of Array F32) n))
  (let ix (call (of Array I32) n))
  (let iu (call (of Array U32) n))
  (let nan-v (call (of bits F32) 0x7fc00009u32))
  (let neg-z (call (of bits F32) 0x80000000u32))
  (for (in i (..< 0 n))
    (let xv (* (as (- (% (* i 11) 17) 8) F32) 0.5f32))
    (let yv (* (as (- (% (* i 7) 13) 6) F32) 0.5f32))
    (if (and include-nan (== i 5))
      (= xv nan-v)
    )
    (if (== (% i 9) 0)
      (= xv neg-z)
    )
    (= ([] xs i) xv)
    (= ([] ys i) yv)
    (= ([] ix i) (- (as (% (* i 13) 15) I32) 7i32))
    (= ([] iu i) (+ (* (as i U32) 1664525u32) 0xf0f00001u32))
  )
  (let (tuple spw scw siw prw low hiw) (call masked-float-reds-wide xs ys init-sum))
  (let spr init-sum)
  (let scr init-sum)
  (let sir init-sum)
  (let prr 1.0f32)
  (let lor 1000.0f32)
  (let hir -1000.0f32)
  (if (> n 0)
    (let lsp (call (of Array F32) 8))
    (let lsc (call (of Array F32) 8))
    (let lsi (call (of Array F32) 8))
    (let lpr (call (of Array F32) 8))
    (= ([] lsp 0) init-sum)
    (= ([] lsc 0) init-sum)
    (= ([] lsi 0) init-sum)
    (= ([] lpr 0) 1.0f32)
    (for (in k (..< 1 8))
      (= ([] lsp k) 0.0f32)
      (= ([] lsc k) 0.0f32)
      (= ([] lsi k) 0.0f32)
      (= ([] lpr k) 1.0f32)
    )
    (for (in i (..< 0 n))
      (let x ([] xs i))
      (let y ([] ys i))
      (let lane (% i 8))
      (if (> x 0.0f32)
        (+= ([] lsp lane) x)
      )
      (if (> x 0.0f32)
        (+= ([] lsi lane) x)
        (else
          (+= ([] lsi lane) y)
        )
      )
      (if (and (!= x 0.0f32) (< x 3.0f32))
        (*= ([] lpr lane) (+ 1.0f32 (* x 0.0625f32)))
      )
      (if (> y -2.0f32)
        (= lor (call min lor y))
      )
      (if (< y 2.0f32)
        (= hir (call max hir y))
      )
      (if (<= x 0.0f32)
        (continue)
      )
      (+= ([] lsc lane) x)
    )
    (= spr (+ (+ (+ ([] lsp 0) ([] lsp 1)) (+ ([] lsp 2) ([] lsp 3))) (+ (+ ([] lsp 4) ([] lsp 5)) (+ ([] lsp 6) ([] lsp 7)))))
    (= scr (+ (+ (+ ([] lsc 0) ([] lsc 1)) (+ ([] lsc 2) ([] lsc 3))) (+ (+ ([] lsc 4) ([] lsc 5)) (+ ([] lsc 6) ([] lsc 7)))))
    (= sir (+ (+ (+ ([] lsi 0) ([] lsi 1)) (+ ([] lsi 2) ([] lsi 3))) (+ (+ ([] lsi 4) ([] lsi 5)) (+ ([] lsi 6) ([] lsi 7)))))
    (= prr (* (* (* ([] lpr 0) ([] lpr 1)) (* ([] lpr 2) ([] lpr 3))) (* (* ([] lpr 4) ([] lpr 5)) (* ([] lpr 6) ([] lpr 7)))))
  )
  (if (or (not (call same-bits spw spr)) (not (call same-bits scw scr)) (not (call same-bits siw sir)) (not (call same-bits prw prr)) (not (call same-bits low lor)) (not (call same-bits hiw hir)))
    (return false)
  )
  (let (tuple ispw isnw icw ipw ibow ibaw) (call masked-int-reds-wide ix iu))
  (let ispr 7i32)
  (let isnr 3i32)
  (let icr 0i32)
  (let ipr 1i32)
  (let ibor 0u32)
  (let ibar 0xffffffffu32)
  (for (in i (..< 0 n))
    (let x ([] ix i))
    (let u ([] iu i))
    (if (> x 0i32)
      (+= ispr x)
      (+= icr 1i32)
    )
    (if (not (> x 0i32))
      (+= isnr x)
      (= ibor (/or/ ibor u))
    )
    (if (> x 2i32)
      (*= ipr (+ (/and/ x 3i32) 1i32))
      (= ibar (/and/ ibar u))
    )
  )
  (if (or (!= ispw ispr) (!= isnw isnr) (!= icw icr) (!= ipw ipr) (!= ibow ibor) (!= ibaw ibar))
    (return false)
  )
  (return true)
)

(fn-do _ check-neg-zero-all-masked Bool
  (param n Size)
  (let neg-z (call (of bits F32) 0x80000000u32))
  (let xs (call (of Array F32) n))
  (for (in i (..< 0 n))
    (= ([] xs i) -1.0f32)
  )
  (let s neg-z)
  (for-all (in i (..< 0 (. xs length)))
    (let x ([] xs i))
    (if (> x 0.0f32)
      (+= s x)
    )
  )
  (let ref neg-z)
  (if (> n 0)
    (let ls (call (of Array F32) 8))
    (= ([] ls 0) neg-z)
    (for (in k (..< 1 8))
      (= ([] ls k) 0.0f32)
    )
    (= ref (+ (+ (+ ([] ls 0) ([] ls 1)) (+ ([] ls 2) ([] ls 3))) (+ (+ ([] ls 4) ([] ls 5)) (+ ([] ls 6) ([] ls 7)))))
  )
  (return (call same-bits s ref))
)

(main
  (let sizes (list 0 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 63 64 65 129))
  (let neg-z (call (of bits F32) 0x80000000u32))
  (let ok true)
  (for (in n sizes)
    (if (not (call check-masked-red-size n false 0.0f32))
      (= ok false)
    )
    (if (not (call check-masked-red-size n true neg-z))
      (= ok false)
    )
    (if (not (call check-neg-zero-all-masked n))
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

### Widened F32x4-element structs and u8 mask stores match scalar across lengths and slices

```brix warn
(import /core)
(import /core/intrinsics)
(import /core/lanes)

(type + Sphere4 (is Struct)
  (prop + v F32x4)
  (fn-expr + cx F32 :get @inline
    ([] v 0)
  )
  (fn-expr + cy F32 :get @inline
    ([] v 1)
  )
  (fn-expr + cz F32 :get @inline
    ([] v 2)
  )
  (fn-expr + r F32 :get @inline
    ([] v 3)
  )
)

(fn-do _ cull6-wide _
  (param spheres (of Array Sphere4))
  (param out (of Array U8))
  (param out-tag (of Array U8))
  (param nx0 F32)
  (param ny0 F32)
  (param nz0 F32)
  (param d0 F32)
  (param nx1 F32)
  (param ny1 F32)
  (param nz1 F32)
  (param d1 F32)
  (for-all (in i (..< 0 (. spheres length)))
    (let s ([] spheres i))
    (let cx (. s cx))
    (let cy (. s cy))
    (let cz (. s cz))
    (let r (. s r))
    (let vis
      (and
        (>= (+ (+ (+ (* nx0 cx) (* ny0 cy)) (* nz0 cz)) (+ d0 r)) 0.0f32)
        (>= (+ (+ (+ (* nx1 cx) (* ny1 cy)) (* nz1 cz)) (+ d1 r)) 0.0f32)
        (>= (+ cy r) -5.0f32)
        (>= (+ (- cy) r) -5.0f32)
        (>= (+ cz r) -4.0f32)
        (>= (+ (- cz) r) -12.0f32)
      )
    )
    (= ([] out i) (if-expr vis 1u8 0u8))
    (= ([] out-tag i) (if-expr vis 255u8 7u8))
  )
)

(fn-do _ scale-spheres-wide _
  (param spheres (of Array Sphere4))
  (param scale F32)
  (for-all (in i (..< 0 (. spheres length)))
    (let s ([] spheres i))
    (= ([] spheres i) (call Sphere4 (call F32x4 (* (. s cx) scale) (+ (. s cy) 1.5f32) (- (. s cz) 0.5f32) (* (. s r) 2.0f32))))
  )
)

(fn-expr _ same-f32-bits Bool
  (param a F32)
  (param b F32)
  (== (call (of bits U32) a) (call (of bits U32) b))
)

(fn-do _ check-cull-size Bool
  (param n Size)
  (let sw (call (of Array Sphere4) n))
  (let sr (call (of Array Sphere4) n))
  (let ow (call (of Array U8) n))
  (let or-arr (call (of Array U8) n))
  (let tw (call (of Array U8) n))
  (let tr (call (of Array U8) n))
  (for (in i (..< 0 n))
    (let cx (* (as (- (% (* i 17) 31) 15) F32) 0.75f32))
    (let cy (* (as (- (% (* i 13) 29) 14) F32) 0.5f32))
    (let cz (* (as (- (% (* i 11) 23) 8) F32) 0.75f32))
    (let r (* (as (+ (% i 7) 1) F32) 0.25f32))
    (let sp (call Sphere4 (call F32x4 cx cy cz r)))
    (= ([] sw i) sp)
    (= ([] sr i) sp)
  )
  (call cull6-wide ([] sw (..< 0 n)) ([] ow (..< 0 n)) ([] tw (..< 0 n)) 0.875f32 0.0f32 0.25f32 4.0f32 -0.875f32 0.0f32 0.25f32 4.0f32)
  (for (in i (..< 0 n))
    (let s ([] sr i))
    (let cx (. s cx))
    (let cy (. s cy))
    (let cz (. s cz))
    (let r (. s r))
    (let vis
      (and
        (>= (+ (+ (+ (* 0.875f32 cx) (* 0.0f32 cy)) (* 0.25f32 cz)) (+ 4.0f32 r)) 0.0f32)
        (>= (+ (+ (+ (* -0.875f32 cx) (* 0.0f32 cy)) (* 0.25f32 cz)) (+ 4.0f32 r)) 0.0f32)
        (>= (+ cy r) -5.0f32)
        (>= (+ (- cy) r) -5.0f32)
        (>= (+ cz r) -4.0f32)
        (>= (+ (- cz) r) -12.0f32)
      )
    )
    (= ([] or-arr i) (if-expr vis 1u8 0u8))
    (= ([] tr i) (if-expr vis 255u8 7u8))
  )
  (call scale-spheres-wide ([] sw (..< 0 n)) 1.25f32)
  (for (in i (..< 0 n))
    (let s ([] sr i))
    (= ([] sr i) (call Sphere4 (call F32x4 (* (. s cx) 1.25f32) (+ (. s cy) 1.5f32) (- (. s cz) 0.5f32) (* (. s r) 2.0f32))))
  )
  (for (in i (..< 0 n))
    (if (or (!= ([] ow i) ([] or-arr i)) (!= ([] tw i) ([] tr i)))
      (return false)
    )
    (let a ([] sw i))
    (let b ([] sr i))
    (if (or (not (call same-f32-bits (. a cx) (. b cx))) (not (call same-f32-bits (. a cy) (. b cy))) (not (call same-f32-bits (. a cz) (. b cz))) (not (call same-f32-bits (. a r) (. b r))))
      (return false)
    )
  )
  (return true)
)

(main
  (let sizes (list 0 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 63 64 65 129))
  (let ok-sizes true)
  (for (in n sizes)
    (if (not (call check-cull-size n))
      (= ok-sizes false)
    )
  )
  (let buf-s (call (of Array Sphere4) 80))
  (let buf-o (call (of Array U8) 80))
  (let buf-t (call (of Array U8) 80))
  (for (in i (..< 0 80))
    (= ([] buf-s i) (call Sphere4 (call F32x4 (* (as (- i 40) F32) 0.5f32) 0.25f32 0.5f32 1.0f32)))
    (= ([] buf-o i) 0xa5u8)
    (= ([] buf-t i) 0x5au8)
  )
  (call cull6-wide ([] buf-s (..< 3 70)) ([] buf-o (..< 3 70)) ([] buf-t (..< 3 70)) 0.875f32 0.0f32 0.25f32 4.0f32 -0.875f32 0.0f32 0.25f32 4.0f32)
  (let ok-guard true)
  (for (in i (..< 0 3))
    (if (or (!= ([] buf-o i) 0xa5u8) (!= ([] buf-t i) 0x5au8))
      (= ok-guard false)
    )
  )
  (for (in i (..< 70 80))
    (if (or (!= ([] buf-o i) 0xa5u8) (!= ([] buf-t i) 0x5au8))
      (= ok-guard false)
    )
  )
  (print (str ok-sizes " " ok-guard))
)
```

```stderr
```

```output
true true
```

### Widened F64 to F32 and F64 to I32/U32 conversions match scalar bit-for-bit on edge cases and lengths

```brix warn
(import /core)
(import /core/intrinsics)
(import /core/lanes)

(type + Pt3D (is Struct)
  (prop + x F64)
  (prop + y F64)
  (prop + z F64)
)

(type + Vec3F (is Struct)
  (prop + x F32)
  (prop + y F32)
  (prop + z F32)
)

(fn-do _ camera-rel-wide _
  (param pts (of Array Pt3D))
  (param out (of Array Vec3F))
  (param cx F64)
  (param cy F64)
  (param cz F64)
  (for-all (in i (..< 0 (. pts length)))
    (let p ([] pts i))
    (= ([] out i) (call Vec3F (as (- (. p x) cx) F32) (as (- (. p y) cy) F32) (as (- (. p z) cz) F32)))
  )
)

(fn-do _ f64-casts-wide _
  (param src (of Array F64))
  (param dst-f32 (of Array F32))
  (param dst-i32 (of Array I32))
  (param dst-u32 (of Array U32))
  (for-all (in i (..< 0 (. src length)))
    (let v ([] src i))
    (= ([] dst-f32 i) (as v F32))
    (= ([] dst-i32 i) (as v I32))
    (= ([] dst-u32 i) (as v U32))
  )
)

(fn-expr _ same-f32 Bool
  (param a F32)
  (param b F32)
  (== (call (of bits U32) a) (call (of bits U32) b))
)

(fn-do _ check-p3-size Bool
  (param n Size)
  (let pts (call (of Array Pt3D) n))
  (let ow (call (of Array Vec3F) n))
  (let or-arr (call (of Array Vec3F) n))
  (let fsrc (call (of Array F64) n))
  (let fw (call (of Array F32) n))
  (let fr (call (of Array F32) n))
  (let iw (call (of Array I32) n))
  (let ir-arr (call (of Array I32) n))
  (let uw (call (of Array U32) n))
  (let ur (call (of Array U32) n))
  (for (in i (..< 0 n))
    (let x (+ 1000000.0 (* (as (- (% i 31) 15) F64) 0.125)))
    (let y (+ -500000.0 (* (as (- (% (* i 3) 29) 14) F64) 0.0625)))
    (let z (+ 250000.0 (* (as (- (% (* i 7) 23) 11) F64) 0.03125)))
    (= ([] pts i) (call Pt3D x y z))
    (= ([] fsrc i) (+ (* (as (- i 30) F64) 3.141592653589793) 0.3333333333333333))
  )
  (call camera-rel-wide ([] pts (..< 0 n)) ([] ow (..< 0 n)) 1000000.25 -500000.125 250000.0625)
  (for (in i (..< 0 n))
    (let p ([] pts i))
    (= ([] or-arr i) (call Vec3F (as (- (. p x) 1000000.25) F32) (as (- (. p y) -500000.125) F32) (as (- (. p z) 250000.0625) F32)))
  )
  (call f64-casts-wide ([] fsrc (..< 0 n)) ([] fw (..< 0 n)) ([] iw (..< 0 n)) ([] uw (..< 0 n)))
  (for (in i (..< 0 n))
    (let v ([] fsrc i))
    (= ([] fr i) (as v F32))
    (= ([] ir-arr i) (as v I32))
    (= ([] ur i) (as v U32))
  )
  (for (in i (..< 0 n))
    (let a ([] ow i))
    (let b ([] or-arr i))
    (if (or (not (call same-f32 (. a x) (. b x))) (not (call same-f32 (. a y) (. b y))) (not (call same-f32 (. a z) (. b z))))
      (return false)
    )
    (if (or (not (call same-f32 ([] fw i) ([] fr i))) (!= ([] iw i) ([] ir-arr i)) (!= ([] uw i) ([] ur i)))
      (return false)
    )
  )
  (return true)
)

(main
  (let sizes (list 0 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 63 64 65 129))
  (let ok-sizes true)
  (for (in n sizes)
    (if (not (call check-p3-size n))
      (= ok-sizes false)
    )
  )
  (let edge-bits
    (list
      0x0000000000000000u64
      0x8000000000000000u64
      0x7ff0000000000000u64
      0xfff0000000000000u64
      0x7ff8000000000001u64
      0x7ff80000deadbeefu64
      0xfff8123456789abcu64
      0x7ff0000000000001u64
      0x36a0000000000000u64
      0xb6a0000000000000u64
      0x3690000000000000u64
      0x3690000000000001u64
      0x380fffffe0000000u64
      0x380ffffff0000000u64
      0x3810000000000000u64
      0x3600000000000000u64
      0xb600000000000000u64
      0x47efffffe0000000u64
      0x47efffffefffffffu64
      0x47effffff0000000u64
      0xc7effffff0000000u64
      0x3ff0000010000000u64
      0x3ff0000010000001u64
      0x3ff0000030000000u64
      0xbff0000010000000u64
      0xbff0000030000000u64
      0x41e0000000000000u64
      0xc1e0000000000000u64
      0xc1e0000000200000u64
      0x41f0000000000000u64
      0x4310000000000000u64
      0xc310000000000000u64
      0x3ff999999999999au64
      0xbff999999999999au64
    )
  )
  (let en (. edge-bits length))
  (let esrc (call (of Array F64) en))
  (let efw (call (of Array F32) en))
  (let efr (call (of Array F32) en))
  (let eiw (call (of Array I32) en))
  (let eir (call (of Array I32) en))
  (let euw (call (of Array U32) en))
  (let eur (call (of Array U32) en))
  (for (in i (..< 0 en))
    (= ([] esrc i) (call (of bits F64) ([] edge-bits i)))
  )
  (call f64-casts-wide ([] esrc (..< 0 en)) ([] efw (..< 0 en)) ([] eiw (..< 0 en)) ([] euw (..< 0 en)))
  (for (in i (..< 0 en))
    (let v ([] esrc i))
    (= ([] efr i) (as v F32))
    (= ([] eir i) (as v I32))
    (= ([] eur i) (as v U32))
  )
  (let ok-edges true)
  (for (in i (..< 0 en))
    (if (or (not (call same-f32 ([] efw i) ([] efr i))) (!= ([] eiw i) ([] eir i)) (!= ([] euw i) ([] eur i)))
      (= ok-edges false)
    )
  )
  (print (str ok-sizes " " ok-edges))
)
```

```stderr
```

```output
true true
```

### Widened mixed narrow, 32-bit, and 64-bit integer and float loops match scalar

```brix warn
(import /core)
(import /core/intrinsics)
(import /core/lanes)

(type + Pair16 (is Struct)
  (prop + a U16)
  (prop + b I16)
)

(fn-do _ mixed-narrow-a-wide _
  (param in-u8 (of Array U8))
  (param in-i8 (of Array I8))
  (param in-p16 (of Array Pair16))
  (param in-f32 (of Array F32))
  (param out-u8 (of Array U8))
  (param out-i8 (of Array I8))
  (param bias I8)
  (for-all (in i (..< 0 (. in-u8 length)))
    (let b ([] in-u8 i))
    (let sb ([] in-i8 i))
    (let p ([] in-p16 i))
    (let f ([] in-f32 i))
    (let b-sum (+ b 200u8))
    (let b-sh (/zrshift/ b 3u8))
    (let sb-sum (+ sb bias))
    (let sb-sh (/rshift/ sb 2i8))
    (let from-f32-u8 (as f U8))
    (let from-f32-i8 (as f I8))
    (let pick (if-expr (< b 128u8) b-sum b-sh))
    (= ([] out-u8 i) (/xor/ pick from-f32-u8))
    (= ([] out-i8 i) (+ (+ sb-sum from-f32-i8) (+ sb-sh (as (. p a) I8))))
  )
)

(fn-do _ mixed-narrow-b-wide _
  (param in-u8 (of Array U8))
  (param in-i8 (of Array I8))
  (param in-p16 (of Array Pair16))
  (param in-f32 (of Array F32))
  (param out-u16 (of Array U16))
  (param out-i16 (of Array I16))
  (for-all (in i (..< 0 (. in-u8 length)))
    (let b ([] in-u8 i))
    (let sb ([] in-i8 i))
    (let p ([] in-p16 i))
    (let f ([] in-f32 i))
    (let from-i8-u16 (as sb U16))
    (let from-f32-i16 (as f I16))
    (= ([] out-u16 i) (+ (+ (. p a) from-i8-u16) (as b U16)))
    (= ([] out-i16 i) (+ (. p b) from-f32-i16))
  )
)

(fn-do _ mixed-narrow-c-wide _
  (param in-u8 (of Array U8))
  (param in-i8 (of Array I8))
  (param in-p16 (of Array Pair16))
  (param in-f32 (of Array F32))
  (param out-u32 (of Array U32))
  (param out-i64 (of Array I64))
  (param out-f64 (of Array F64))
  (for-all (in i (..< 0 (. in-u8 length)))
    (let b ([] in-u8 i))
    (let sb ([] in-i8 i))
    (let p ([] in-p16 i))
    (let f ([] in-f32 i))
    (let gt (> sb 0i8))
    (let mask-u32 (if-expr gt 1u32 0u32))
    (let from-i8-u32 (as sb U32))
    (let from-i8-i64 (as sb I64))
    (= ([] out-u32 i) (+ (+ from-i8-u32 (as (. p a) U32)) mask-u32))
    (= ([] out-i64 i) (+ (+ from-i8-i64 (as (. p b) I64)) (as f I64)))
    (= ([] out-f64 i) (+ (+ (as b F64) (as (. p b) F64)) (as f F64)))
  )
)

(fn-do _ partial-rmw-16-wide _
  (param ps (of Array Pair16))
  (param delta U16)
  (for-all (in i (..< 0 (. ps length)))
    (= (. ([] ps i) a) (+ (. ([] ps i) a) delta))
  )
)

(fn-do _ pure-64-wide _
  (param xs (of Array F64))
  (param ys (of Array I64))
  (param out-f (of Array F64))
  (param out-i (of Array I64))
  (for-all (in i (..< 0 (. xs length)))
    (let x ([] xs i))
    (let y ([] ys i))
    (let pos (> x 0.0))
    (= ([] out-f i) (if-expr pos (call sqrt x) (- x)))
    (= ([] out-i i) (if-expr (>= y 0i64) (+ y 10i64) (- y)))
  )
)

(fn-expr _ same-f64 Bool
  (param a F64)
  (param b F64)
  (== (call (of bits U64) a) (call (of bits U64) b))
)

(fn-do _ check-mixed-size Bool
  (param n Size)
  (let iu8 (call (of Array U8) n))
  (let ii8 (call (of Array I8) n))
  (let ip16 (call (of Array Pair16) n))
  (let if32 (call (of Array F32) n))
  (let ou8w (call (of Array U8) n))
  (let ou8r (call (of Array U8) n))
  (let oi8w (call (of Array I8) n))
  (let oi8r (call (of Array I8) n))
  (let ou16w (call (of Array U16) n))
  (let ou16r (call (of Array U16) n))
  (let oi16w (call (of Array I16) n))
  (let oi16r (call (of Array I16) n))
  (let ou32w (call (of Array U32) n))
  (let ou32r (call (of Array U32) n))
  (let oi64w (call (of Array I64) n))
  (let oi64r (call (of Array I64) n))
  (let of64w (call (of Array F64) n))
  (let of64r (call (of Array F64) n))
  (let rmw-w (call (of Array Pair16) n))
  (let rmw-r (call (of Array Pair16) n))
  (let x64 (call (of Array F64) n))
  (let y64 (call (of Array I64) n))
  (let f64w (call (of Array F64) n))
  (let f64r (call (of Array F64) n))
  (let i64w (call (of Array I64) n))
  (let i64r (call (of Array I64) n))
  (for (in i (..< 0 n))
    (= ([] iu8 i) (as (% (* i 37) 256) U8))
    (= ([] ii8 i) (as (- (% (* i 29) 256) 128) I8))
    (let p (call Pair16 (as (+ (* i 977) 13) U16) (as (- (% (* i 1117) 65536) 32768) I16)))
    (= ([] ip16 i) p)
    (= ([] rmw-w i) p)
    (= ([] rmw-r i) p)
    (let fv (* (as (- (% (* i 19) 61) 30) F32) 11.25f32))
    (if (== (% i 13) 0)
      (= fv (call (of bits F32) 0x7fc00001u32))
    )
    (= ([] if32 i) fv)
    (= ([] x64 i) (* (as (- (% i 17) 8) F64) 1.25))
    (= ([] y64 i) (* (as (- (% i 19) 9) I64) 10000000000i64))
  )
  (call mixed-narrow-a-wide ([] iu8 (..< 0 n)) ([] ii8 (..< 0 n)) ([] ip16 (..< 0 n)) ([] if32 (..< 0 n)) ([] ou8w (..< 0 n)) ([] oi8w (..< 0 n)) -75i8)
  (call mixed-narrow-b-wide ([] iu8 (..< 0 n)) ([] ii8 (..< 0 n)) ([] ip16 (..< 0 n)) ([] if32 (..< 0 n)) ([] ou16w (..< 0 n)) ([] oi16w (..< 0 n)))
  (call mixed-narrow-c-wide ([] iu8 (..< 0 n)) ([] ii8 (..< 0 n)) ([] ip16 (..< 0 n)) ([] if32 (..< 0 n)) ([] ou32w (..< 0 n)) ([] oi64w (..< 0 n)) ([] of64w (..< 0 n)))
  (for (in i (..< 0 n))
    (let b ([] iu8 i))
    (let sb ([] ii8 i))
    (let p ([] ip16 i))
    (let f ([] if32 i))
    (let b-sum (+ b 200u8))
    (let b-sh (/zrshift/ b 3u8))
    (let sb-sum (+ sb -75i8))
    (let sb-sh (/rshift/ sb 2i8))
    (let gt (> sb 0i8))
    (let mask-u32 (if-expr gt 1u32 0u32))
    (let from-i8-u16 (as sb U16))
    (let from-i8-u32 (as sb U32))
    (let from-i8-i64 (as sb I64))
    (let from-f32-u8 (as f U8))
    (let from-f32-i8 (as f I8))
    (let from-f32-i16 (as f I16))
    (let pick (if-expr (< b 128u8) b-sum b-sh))
    (= ([] ou8r i) (/xor/ pick from-f32-u8))
    (= ([] oi8r i) (+ (+ sb-sum from-f32-i8) (+ sb-sh (as (. p a) I8))))
    (= ([] ou16r i) (+ (+ (. p a) from-i8-u16) (as b U16)))
    (= ([] oi16r i) (+ (. p b) from-f32-i16))
    (= ([] ou32r i) (+ (+ from-i8-u32 (as (. p a) U32)) mask-u32))
    (= ([] oi64r i) (+ (+ from-i8-i64 (as (. p b) I64)) (as f I64)))
    (= ([] of64r i) (+ (+ (as b F64) (as (. p b) F64)) (as f F64)))
  )
  (call partial-rmw-16-wide ([] rmw-w (..< 0 n)) 12345u16)
  (for (in i (..< 0 n))
    (= (. ([] rmw-r i) a) (+ (. ([] rmw-r i) a) 12345u16))
  )
  (call pure-64-wide ([] x64 (..< 0 n)) ([] y64 (..< 0 n)) ([] f64w (..< 0 n)) ([] i64w (..< 0 n)))
  (for (in i (..< 0 n))
    (let x ([] x64 i))
    (let y ([] y64 i))
    (let pos (> x 0.0))
    (= ([] f64r i) (if-expr pos (call sqrt x) (- x)))
    (= ([] i64r i) (if-expr (>= y 0i64) (+ y 10i64) (- y)))
  )
  (for (in i (..< 0 n))
    (if (or (!= ([] ou8w i) ([] ou8r i)) (!= ([] oi8w i) ([] oi8r i)) (!= ([] ou16w i) ([] ou16r i)) (!= ([] oi16w i) ([] oi16r i)) (!= ([] ou32w i) ([] ou32r i)) (!= ([] oi64w i) ([] oi64r i)) (not (call same-f64 ([] of64w i) ([] of64r i))))
      (return false)
    )
    (let rw ([] rmw-w i))
    (let rr ([] rmw-r i))
    (if (or (!= (. rw a) (. rr a)) (!= (. rw b) (. rr b)))
      (return false)
    )
    (if (or (not (call same-f64 ([] f64w i) ([] f64r i))) (!= ([] i64w i) ([] i64r i)))
      (return false)
    )
  )
  (return true)
)

(main
  (let sizes (list 0 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 63 64 65 129))
  (let ok-sizes true)
  (for (in n sizes)
    (if (not (call check-mixed-size n))
      (= ok-sizes false)
    )
  )
  (let g-p16 (call (of Array Pair16) 40))
  (for (in i (..< 0 40))
    (= ([] g-p16 i) (call Pair16 100u16 -50i16))
  )
  (call partial-rmw-16-wide ([] g-p16 (..< 3 34)) 7u16)
  (let ok-guard true)
  (for (in i (..< 0 3))
    (let p ([] g-p16 i))
    (if (or (!= (. p a) 100u16) (!= (. p b) -50i16))
      (= ok-guard false)
    )
  )
  (for (in i (..< 3 34))
    (let p ([] g-p16 i))
    (if (or (!= (. p a) 107u16) (!= (. p b) -50i16))
      (= ok-guard false)
    )
  )
  (for (in i (..< 34 40))
    (let p ([] g-p16 i))
    (if (or (!= (. p a) 100u16) (!= (. p b) -50i16))
      (= ok-guard false)
    )
  )
  (print (str ok-sizes " " ok-guard))
)
```

```stderr
```

```output
true true
```
