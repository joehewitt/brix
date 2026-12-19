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
