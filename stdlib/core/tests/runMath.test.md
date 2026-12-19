# Math

```brix
(main
  (print (+ 1 1))
)
```

```output
2
```

```brix
(main
  (print (call local-sqrt 9.0))
)

(fn-expr + sqrt F64
  (param value F64)
  (+ value 1.0)
)

(fn-expr + local-sqrt F64
  (param value F64)
  (call sqrt value)
)
```

```output
10
```

### Fused multiply-add computes a single rounding in both F64 and F32 while multiplication then addition stays unfused.

```brix
(import /core/intrinsics)
(blank)

(main
  (let eps64 (/ 1.0 4503599627370496.0))
  (let a64 (+ 1.0 eps64))
  (let c64 (- (+ 1.0 (* 2.0 eps64))))
  (print (== (call fma64 a64 a64 c64) (* eps64 eps64)))
  (print (== (call unfused64 a64 a64 c64) 0.0))
  (print (call fma64 3.0 4.0 5.0))
  (print (call fma64 -2.5 4.0 1.5))
  (blank)
  (let eps32 (/ 1.0f32 8388608.0f32))
  (let a32 (+ 1.0f32 eps32))
  (let c32 (- (+ 1.0f32 (* 2.0f32 eps32))))
  (print (== (call fma32 a32 a32 c32) (* eps32 eps32)))
  (print (== (call unfused32 a32 a32 c32) 0.0f32))
  (print (as (call fma32 3.0f32 4.0f32 5.0f32) UnitString))
  (print (call fma32 -2.5f32 4.0f32 1.5f32))
)

(fn-expr + fma64 F64
  (param a F64)
  (param b F64)
  (param c F64)
  (call fma a b c)
)

(fn-expr + unfused64 F64
  (param a F64)
  (param b F64)
  (param c F64)
  (+ (* a b) c)
)

(fn-expr + fma32 F32
  (param a F32)
  (param b F32)
  (param c F32)
  (call fma a b c)
)

(fn-expr + unfused32 F32
  (param a F32)
  (param b F32)
  (param c F32)
  (+ (* a b) c)
)
```

```output
true
true
17
-8.5
true
true
17f32
-8.5
```

### Square root and absolute value preserve exact IEEE 754 behavior for F32 and F64.

```brix
(import /core/intrinsics)
(blank)

(main
  (let zero64 (call id64 0.0))
  (let neg-zero64 (- zero64))
  (let inf64 (/ 1.0 zero64))
  (let neg-inf64 (- inf64))
  (let nan64 (- inf64 inf64))
  (print (call sqrt (call id64 9.0)))
  (print (== (/ 1.0 (call sqrt neg-zero64)) neg-inf64))
  (print (== (/ 1.0 (call sqrt zero64)) inf64))
  (print (== (call sqrt inf64) inf64))
  (print (call is-nan64 (call sqrt (call id64 -1.0))))
  (print (call is-nan64 (call sqrt nan64)))
  (print (call abs (call id64 -3.5)))
  (print (== (/ 1.0 (call abs neg-zero64)) inf64))
  (print (== (call abs neg-inf64) inf64))
  (print (call is-nan64 (call abs nan64)))
  (blank)
  (let zero32 (call id32 0.0f32))
  (let neg-zero32 (- zero32))
  (let inf32 (/ 1.0f32 zero32))
  (let neg-inf32 (- inf32))
  (let nan32 (- inf32 inf32))
  (print (as (call sqrt (call id32 9.0f32)) UnitString))
  (print (== (call sqrt (call id32 2.0f32)) (as (call sqrt (call id64 2.0)) F32)))
  (print (== (call sqrt (call id32 3.0f32)) (as (call sqrt (call id64 3.0)) F32)))
  (print (== (call sqrt (call id32 7.0f32)) (as (call sqrt (call id64 7.0)) F32)))
  (let sub32 (call pow2-neg32 148))
  (print (== (call sqrt sub32) (call pow2-neg32 74)))
  (print (== (/ 1.0f32 (call sqrt neg-zero32)) neg-inf32))
  (print (== (/ 1.0f32 (call sqrt zero32)) inf32))
  (print (== (call sqrt inf32) inf32))
  (print (call is-nan32 (call sqrt (call id32 -1.0f32))))
  (print (call is-nan32 (call sqrt nan32)))
  (print (as (call abs (call id32 -3.5f32)) UnitString))
  (print (== (/ 1.0f32 (call abs neg-zero32)) inf32))
  (print (== (call abs neg-inf32) inf32))
  (print (call is-nan32 (call abs nan32)))
)

(fn-expr + id64 F64
  (param value F64)
  value
)

(fn-expr + id32 F32
  (param value F32)
  value
)

(fn-expr + is-nan64 Bool
  (param value F64)
  (!= value value)
)

(fn-expr + is-nan32 Bool
  (param value F32)
  (!= value value)
)

(fn-do + pow2-neg32 F32
  (param count Int)
  (let value F32 1.0f32)
  (for (in _ (..< 0 count))
    (*= value 0.5f32)
  )
  (return value)
)
```

```output
3
true
true
true
true
true
3.5
true
true
true
3f32
true
true
true
true
true
true
true
true
true
3.5f32
true
true
true
```

### Floor, ceil, round, and trunc handle signed zero, halves, infinities, and NaN in F64 and F32.

```brix
(import /core/intrinsics)
(blank)

(main
  (let z64 (call id64 0.0))
  (let nz64 (- z64))
  (let inf64 (/ 1.0 z64))
  (let ninf64 (- inf64))
  (let nan64 (- inf64 inf64))
  (print (call describe64 z64 inf64 ninf64))
  (print (call describe64 nz64 inf64 ninf64))
  (print (call describe64 (call id64 0.25) inf64 ninf64))
  (print (call describe64 (call id64 -0.25) inf64 ninf64))
  (print (call describe64 (call id64 0.5) inf64 ninf64))
  (print (call describe64 (call id64 -0.5) inf64 ninf64))
  (print (call describe64 (call id64 1.5) inf64 ninf64))
  (print (call describe64 (call id64 -1.5) inf64 ninf64))
  (print (call describe64 (call id64 2.5) inf64 ninf64))
  (print (call describe64 (call id64 -2.5) inf64 ninf64))
  (print (call describe64 inf64 inf64 ninf64))
  (print (call describe64 ninf64 inf64 ninf64))
  (print (call describe64 nan64 inf64 ninf64))
  (blank)
  (let z32 (call id32 0.0f32))
  (let nz32 (- z32))
  (let inf32 (/ 1.0f32 z32))
  (let ninf32 (- inf32))
  (let nan32 (- inf32 inf32))
  (print (call describe32 z32 inf32 ninf32))
  (print (call describe32 nz32 inf32 ninf32))
  (print (call describe32 (call id32 0.25f32) inf32 ninf32))
  (print (call describe32 (call id32 -0.25f32) inf32 ninf32))
  (print (call describe32 (call id32 0.5f32) inf32 ninf32))
  (print (call describe32 (call id32 -0.5f32) inf32 ninf32))
  (print (call describe32 (call id32 1.5f32) inf32 ninf32))
  (print (call describe32 (call id32 -1.5f32) inf32 ninf32))
  (print (call describe32 (call id32 2.5f32) inf32 ninf32))
  (print (call describe32 (call id32 -2.5f32) inf32 ninf32))
  (print (call describe32 inf32 inf32 ninf32))
  (print (call describe32 ninf32 inf32 ninf32))
  (print (call describe32 nan32 inf32 ninf32))
)

(fn-expr + id64 F64
  (param value F64)
  value
)

(fn-expr + id32 F32
  (param value F32)
  value
)

(fn-expr + fmt64 String
  (param value F64)
  (param inf F64)
  (param ninf F64)
  (case? (!= value value)
    "nan"
  )
  (case? (== value inf)
    "+inf"
  )
  (case? (== value ninf)
    "-inf"
  )
  (case? (== value 0.0)
    (if-expr (== (/ 1.0 value) ninf) "-0" "+0")
  )
  (default
    (str value)
  )
)

(fn-expr + fmt32 String
  (param value F32)
  (param inf F32)
  (param ninf F32)
  (case? (!= value value)
    "nan"
  )
  (case? (== value inf)
    "+inf"
  )
  (case? (== value ninf)
    "-inf"
  )
  (case? (== value 0.0f32)
    (if-expr (== (/ 1.0f32 value) ninf) "-0" "+0")
  )
  (default
    (str value)
  )
)

(fn-expr + describe64 String
  (param value F64)
  (param inf F64)
  (param ninf F64)
  (str
    (call fmt64 (call floor value) inf ninf)
    " "
    (call fmt64 (call ceil value) inf ninf)
    " "
    (call fmt64 (call round value) inf ninf)
    " "
    (call fmt64 (call trunc value) inf ninf)
  )
)

(fn-expr + describe32 String
  (param value F32)
  (param inf F32)
  (param ninf F32)
  (str
    (call fmt32 (call floor value) inf ninf)
    " "
    (call fmt32 (call ceil value) inf ninf)
    " "
    (call fmt32 (call round value) inf ninf)
    " "
    (call fmt32 (call trunc value) inf ninf)
  )
)
```

```output
+0 +0 +0 +0
-0 -0 -0 -0
+0 1 +0 +0
-1 -0 -0 -0
+0 1 1 +0
-1 -0 -1 -0
1 2 2 1
-2 -1 -2 -1
2 3 3 2
-3 -2 -3 -2
+inf +inf +inf +inf
-inf -inf -inf -inf
nan nan nan nan
+0 +0 +0 +0
-0 -0 -0 -0
+0 1 +0 +0
-1 -0 -0 -0
+0 1 1 +0
-1 -0 -1 -0
1 2 2 1
-2 -1 -2 -1
2 3 3 2
-3 -2 -3 -2
+inf +inf +inf +inf
-inf -inf -inf -inf
nan nan nan nan
```

### Minimum and maximum follow IEEE 754-2019 in both F64 and F32, propagating NaN and ordering negative zero before positive zero.

```brix
(import /core/intrinsics)
(blank)

(main
  (let z64 (call id64 0.0))
  (let nz64 (- z64))
  (let inf64 (/ 1.0 z64))
  (let ninf64 (- inf64))
  (let nan64 (- inf64 inf64))
  (print (call min (call id64 1.5) (call id64 3.5)))
  (print (call min (call id64 3.5) (call id64 1.5)))
  (print (call max (call id64 1.5) (call id64 3.5)))
  (print (call max (call id64 3.5) (call id64 1.5)))
  (print (call min (call id64 -4.5) (call id64 -1.5)))
  (print (call min (call id64 -1.5) (call id64 -4.5)))
  (print (call max (call id64 -4.5) (call id64 -1.5)))
  (print (call max (call id64 -1.5) (call id64 -4.5)))
  (print (== (/ 1.0 (call min nz64 z64)) ninf64))
  (print (== (/ 1.0 (call min z64 nz64)) ninf64))
  (print (== (/ 1.0 (call max nz64 z64)) inf64))
  (print (== (/ 1.0 (call max z64 nz64)) inf64))
  (print (call is-nan64 (call min nan64 (call id64 42.0))))
  (print (call is-nan64 (call min (call id64 42.0) nan64)))
  (print (call is-nan64 (call max nan64 (call id64 42.0))))
  (print (call is-nan64 (call max (call id64 42.0) nan64)))
  (print (call is-nan64 (call min nan64 nan64)))
  (print (call is-nan64 (call max nan64 nan64)))
  (blank)
  (let z32 (call id32 0.0f32))
  (let nz32 (- z32))
  (let inf32 (/ 1.0f32 z32))
  (let ninf32 (- inf32))
  (let nan32 (- inf32 inf32))
  (print (as (call min (call id32 1.5f32) (call id32 3.5f32)) UnitString))
  (print (as (call min (call id32 3.5f32) (call id32 1.5f32)) UnitString))
  (print (as (call max (call id32 1.5f32) (call id32 3.5f32)) UnitString))
  (print (as (call max (call id32 3.5f32) (call id32 1.5f32)) UnitString))
  (print (call min (call id32 -4.5f32) (call id32 -1.5f32)))
  (print (call min (call id32 -1.5f32) (call id32 -4.5f32)))
  (print (call max (call id32 -4.5f32) (call id32 -1.5f32)))
  (print (call max (call id32 -1.5f32) (call id32 -4.5f32)))
  (print (== (/ 1.0f32 (call min nz32 z32)) ninf32))
  (print (== (/ 1.0f32 (call min z32 nz32)) ninf32))
  (print (== (/ 1.0f32 (call max nz32 z32)) inf32))
  (print (== (/ 1.0f32 (call max z32 nz32)) inf32))
  (print (call is-nan32 (call min nan32 (call id32 42.0f32))))
  (print (call is-nan32 (call min (call id32 42.0f32) nan32)))
  (print (call is-nan32 (call max nan32 (call id32 42.0f32))))
  (print (call is-nan32 (call max (call id32 42.0f32) nan32)))
  (print (call is-nan32 (call min nan32 nan32)))
  (print (call is-nan32 (call max nan32 nan32)))
)

(fn-expr + id64 F64
  (param value F64)
  value
)

(fn-expr + id32 F32
  (param value F32)
  value
)

(fn-expr + is-nan64 Bool
  (param value F64)
  (!= value value)
)

(fn-expr + is-nan32 Bool
  (param value F32)
  (!= value value)
)
```

```output
1.5
1.5
3.5
3.5
-4.5
-4.5
-1.5
-1.5
true
true
true
true
true
true
true
true
true
true
1.5f32
1.5f32
3.5f32
3.5f32
-4.5
-4.5
-1.5
-1.5
true
true
true
true
true
true
true
true
true
true
```
