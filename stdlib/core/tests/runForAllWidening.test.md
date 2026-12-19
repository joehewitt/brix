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

### Struct value reports struct splitting blocker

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
Warning: Cannot widen for-all: struct Pair needs splitting
<no file:13>
      (for-all (in i (..< 0 (. out length)))
      ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^
```

```output
13
```

### Varying branch reports if-conversion blocker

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
Warning: Cannot widen for-all: varying branch needs if-conversion
<no file:6>
      (for-all (in i (..< 0 (. xs length)))
      ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^
```

```output
0 3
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
