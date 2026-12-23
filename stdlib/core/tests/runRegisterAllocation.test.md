# Register allocation

### regalloc FPR scratch: 8 live doubles survive a call in straight-line code

```brix
(main
  (let f0 0.25)
  (let f1 1.25)
  (let f2 2.25)
  (let f3 3.25)
  (let f4 4.25)
  (let f5 5.25)
  (let f6 6.25)
  (let f7 7.25)
  (call poke)
  (let fsum 0.0)
  (+= fsum (* f0 1.0))
  (+= fsum (* f1 2.0))
  (+= fsum (* f2 3.0))
  (+= fsum (* f3 4.0))
  (+= fsum (* f4 5.0))
  (+= fsum (* f5 6.0))
  (+= fsum (* f6 7.0))
  (+= fsum (* f7 8.0))
  (print fsum)
)

(fn-do + poke _
  (let x 1)
  (+= x 1)
)
```

```output
177
```

### regalloc FPR scratch: 9 live doubles survive a call in straight-line code

```brix
(main
  (let f0 0.25)
  (let f1 1.25)
  (let f2 2.25)
  (let f3 3.25)
  (let f4 4.25)
  (let f5 5.25)
  (let f6 6.25)
  (let f7 7.25)
  (let f8 8.25)
  (call poke)
  (let fsum 0.0)
  (+= fsum (* f0 1.0))
  (+= fsum (* f1 2.0))
  (+= fsum (* f2 3.0))
  (+= fsum (* f3 4.0))
  (+= fsum (* f4 5.0))
  (+= fsum (* f5 6.0))
  (+= fsum (* f6 7.0))
  (+= fsum (* f7 8.0))
  (+= fsum (* f8 9.0))
  (print fsum)
)

(fn-do + poke _
  (let x 1)
  (+= x 1)
)
```

```output
251.25
```

### regalloc FPR scratch: 12 live doubles survive a call in straight-line code

```brix
(main
  (let f0 0.25)
  (let f1 1.25)
  (let f2 2.25)
  (let f3 3.25)
  (let f4 4.25)
  (let f5 5.25)
  (let f6 6.25)
  (let f7 7.25)
  (let f8 8.25)
  (let f9 9.25)
  (let f10 10.25)
  (let f11 11.25)
  (call poke)
  (let fsum 0.0)
  (+= fsum (* f0 1.0))
  (+= fsum (* f1 2.0))
  (+= fsum (* f2 3.0))
  (+= fsum (* f3 4.0))
  (+= fsum (* f4 5.0))
  (+= fsum (* f5 6.0))
  (+= fsum (* f6 7.0))
  (+= fsum (* f7 8.0))
  (+= fsum (* f8 9.0))
  (+= fsum (* f9 10.0))
  (+= fsum (* f10 11.0))
  (+= fsum (* f11 12.0))
  (print fsum)
)

(fn-do + poke _
  (let x 1)
  (+= x 1)
)
```

```output
591.5
```

### regalloc FPR scratch: 40 live doubles survive a call in straight-line code

```brix
(main
  (let f0 0.25)
  (let f1 1.25)
  (let f2 2.25)
  (let f3 3.25)
  (let f4 4.25)
  (let f5 5.25)
  (let f6 6.25)
  (let f7 7.25)
  (let f8 8.25)
  (let f9 9.25)
  (let f10 10.25)
  (let f11 11.25)
  (let f12 12.25)
  (let f13 13.25)
  (let f14 14.25)
  (let f15 15.25)
  (let f16 16.25)
  (let f17 17.25)
  (let f18 18.25)
  (let f19 19.25)
  (let f20 20.25)
  (let f21 21.25)
  (let f22 22.25)
  (let f23 23.25)
  (let f24 24.25)
  (let f25 25.25)
  (let f26 26.25)
  (let f27 27.25)
  (let f28 28.25)
  (let f29 29.25)
  (let f30 30.25)
  (let f31 31.25)
  (let f32 32.25)
  (let f33 33.25)
  (let f34 34.25)
  (let f35 35.25)
  (let f36 36.25)
  (let f37 37.25)
  (let f38 38.25)
  (let f39 39.25)
  (call poke)
  (let fsum 0.0)
  (+= fsum (* f0 1.0))
  (+= fsum (* f1 2.0))
  (+= fsum (* f2 3.0))
  (+= fsum (* f3 4.0))
  (+= fsum (* f4 5.0))
  (+= fsum (* f5 6.0))
  (+= fsum (* f6 7.0))
  (+= fsum (* f7 8.0))
  (+= fsum (* f8 9.0))
  (+= fsum (* f9 10.0))
  (+= fsum (* f10 11.0))
  (+= fsum (* f11 12.0))
  (+= fsum (* f12 13.0))
  (+= fsum (* f13 14.0))
  (+= fsum (* f14 15.0))
  (+= fsum (* f15 16.0))
  (+= fsum (* f16 17.0))
  (+= fsum (* f17 18.0))
  (+= fsum (* f18 19.0))
  (+= fsum (* f19 20.0))
  (+= fsum (* f20 21.0))
  (+= fsum (* f21 22.0))
  (+= fsum (* f22 23.0))
  (+= fsum (* f23 24.0))
  (+= fsum (* f24 25.0))
  (+= fsum (* f25 26.0))
  (+= fsum (* f26 27.0))
  (+= fsum (* f27 28.0))
  (+= fsum (* f28 29.0))
  (+= fsum (* f29 30.0))
  (+= fsum (* f30 31.0))
  (+= fsum (* f31 32.0))
  (+= fsum (* f32 33.0))
  (+= fsum (* f33 34.0))
  (+= fsum (* f34 35.0))
  (+= fsum (* f35 36.0))
  (+= fsum (* f36 37.0))
  (+= fsum (* f37 38.0))
  (+= fsum (* f38 39.0))
  (+= fsum (* f39 40.0))
  (print fsum)
)

(fn-do + poke _
  (let x 1)
  (+= x 1)
)
```

```output
21525
```

### regalloc FPR scratch: 8 loop-carried doubles survive repeated calls

```brix
(main
  (let f0 0.25)
  (let f1 1.25)
  (let f2 2.25)
  (let f3 3.25)
  (let f4 4.25)
  (let f5 5.25)
  (let f6 6.25)
  (let f7 7.25)
  (let fsum 0.0)
  (for (in iteration (..< 0 3))
    (+= f0 0.5)
    (+= f1 0.5)
    (+= f2 0.5)
    (+= f3 0.5)
    (+= f4 0.5)
    (+= f5 0.5)
    (+= f6 0.5)
    (+= f7 0.5)
    (call poke)
    (+= fsum (* f0 1.0))
    (+= fsum (* f1 2.0))
    (+= fsum (* f2 3.0))
    (+= fsum (* f3 4.0))
    (+= fsum (* f4 5.0))
    (+= fsum (* f5 6.0))
    (+= fsum (* f6 7.0))
    (+= fsum (* f7 8.0))
  )
  (print fsum)
)

(fn-do + poke _
  (let x 1)
  (+= x 1)
)
```

```output
639
```

### regalloc FPR scratch: 9 loop-carried doubles survive repeated calls

```brix
(main
  (let f0 0.25)
  (let f1 1.25)
  (let f2 2.25)
  (let f3 3.25)
  (let f4 4.25)
  (let f5 5.25)
  (let f6 6.25)
  (let f7 7.25)
  (let f8 8.25)
  (let fsum 0.0)
  (for (in iteration (..< 0 3))
    (+= f0 0.5)
    (+= f1 0.5)
    (+= f2 0.5)
    (+= f3 0.5)
    (+= f4 0.5)
    (+= f5 0.5)
    (+= f6 0.5)
    (+= f7 0.5)
    (+= f8 0.5)
    (call poke)
    (+= fsum (* f0 1.0))
    (+= fsum (* f1 2.0))
    (+= fsum (* f2 3.0))
    (+= fsum (* f3 4.0))
    (+= fsum (* f4 5.0))
    (+= fsum (* f5 6.0))
    (+= fsum (* f6 7.0))
    (+= fsum (* f7 8.0))
    (+= fsum (* f8 9.0))
  )
  (print fsum)
)

(fn-do + poke _
  (let x 1)
  (+= x 1)
)
```

```output
888.75
```

### regalloc FPR scratch: 12 loop-carried doubles survive repeated calls

```brix
(main
  (let f0 0.25)
  (let f1 1.25)
  (let f2 2.25)
  (let f3 3.25)
  (let f4 4.25)
  (let f5 5.25)
  (let f6 6.25)
  (let f7 7.25)
  (let f8 8.25)
  (let f9 9.25)
  (let f10 10.25)
  (let f11 11.25)
  (let fsum 0.0)
  (for (in iteration (..< 0 3))
    (+= f0 0.5)
    (+= f1 0.5)
    (+= f2 0.5)
    (+= f3 0.5)
    (+= f4 0.5)
    (+= f5 0.5)
    (+= f6 0.5)
    (+= f7 0.5)
    (+= f8 0.5)
    (+= f9 0.5)
    (+= f10 0.5)
    (+= f11 0.5)
    (call poke)
    (+= fsum (* f0 1.0))
    (+= fsum (* f1 2.0))
    (+= fsum (* f2 3.0))
    (+= fsum (* f3 4.0))
    (+= fsum (* f4 5.0))
    (+= fsum (* f5 6.0))
    (+= fsum (* f6 7.0))
    (+= fsum (* f7 8.0))
    (+= fsum (* f8 9.0))
    (+= fsum (* f9 10.0))
    (+= fsum (* f10 11.0))
    (+= fsum (* f11 12.0))
  )
  (print fsum)
)

(fn-do + poke _
  (let x 1)
  (+= x 1)
)
```

```output
2008.5
```

### regalloc FPR scratch: 40 loop-carried doubles survive repeated calls

```brix
(main
  (let f0 0.25)
  (let f1 1.25)
  (let f2 2.25)
  (let f3 3.25)
  (let f4 4.25)
  (let f5 5.25)
  (let f6 6.25)
  (let f7 7.25)
  (let f8 8.25)
  (let f9 9.25)
  (let f10 10.25)
  (let f11 11.25)
  (let f12 12.25)
  (let f13 13.25)
  (let f14 14.25)
  (let f15 15.25)
  (let f16 16.25)
  (let f17 17.25)
  (let f18 18.25)
  (let f19 19.25)
  (let f20 20.25)
  (let f21 21.25)
  (let f22 22.25)
  (let f23 23.25)
  (let f24 24.25)
  (let f25 25.25)
  (let f26 26.25)
  (let f27 27.25)
  (let f28 28.25)
  (let f29 29.25)
  (let f30 30.25)
  (let f31 31.25)
  (let f32 32.25)
  (let f33 33.25)
  (let f34 34.25)
  (let f35 35.25)
  (let f36 36.25)
  (let f37 37.25)
  (let f38 38.25)
  (let f39 39.25)
  (let fsum 0.0)
  (for (in iteration (..< 0 3))
    (+= f0 0.5)
    (+= f1 0.5)
    (+= f2 0.5)
    (+= f3 0.5)
    (+= f4 0.5)
    (+= f5 0.5)
    (+= f6 0.5)
    (+= f7 0.5)
    (+= f8 0.5)
    (+= f9 0.5)
    (+= f10 0.5)
    (+= f11 0.5)
    (+= f12 0.5)
    (+= f13 0.5)
    (+= f14 0.5)
    (+= f15 0.5)
    (+= f16 0.5)
    (+= f17 0.5)
    (+= f18 0.5)
    (+= f19 0.5)
    (+= f20 0.5)
    (+= f21 0.5)
    (+= f22 0.5)
    (+= f23 0.5)
    (+= f24 0.5)
    (+= f25 0.5)
    (+= f26 0.5)
    (+= f27 0.5)
    (+= f28 0.5)
    (+= f29 0.5)
    (+= f30 0.5)
    (+= f31 0.5)
    (+= f32 0.5)
    (+= f33 0.5)
    (+= f34 0.5)
    (+= f35 0.5)
    (+= f36 0.5)
    (+= f37 0.5)
    (+= f38 0.5)
    (+= f39 0.5)
    (call poke)
    (+= fsum (* f0 1.0))
    (+= fsum (* f1 2.0))
    (+= fsum (* f2 3.0))
    (+= fsum (* f3 4.0))
    (+= fsum (* f4 5.0))
    (+= fsum (* f5 6.0))
    (+= fsum (* f6 7.0))
    (+= fsum (* f7 8.0))
    (+= fsum (* f8 9.0))
    (+= fsum (* f9 10.0))
    (+= fsum (* f10 11.0))
    (+= fsum (* f11 12.0))
    (+= fsum (* f12 13.0))
    (+= fsum (* f13 14.0))
    (+= fsum (* f14 15.0))
    (+= fsum (* f15 16.0))
    (+= fsum (* f16 17.0))
    (+= fsum (* f17 18.0))
    (+= fsum (* f18 19.0))
    (+= fsum (* f19 20.0))
    (+= fsum (* f20 21.0))
    (+= fsum (* f21 22.0))
    (+= fsum (* f22 23.0))
    (+= fsum (* f23 24.0))
    (+= fsum (* f24 25.0))
    (+= fsum (* f25 26.0))
    (+= fsum (* f26 27.0))
    (+= fsum (* f27 28.0))
    (+= fsum (* f28 29.0))
    (+= fsum (* f29 30.0))
    (+= fsum (* f30 31.0))
    (+= fsum (* f31 32.0))
    (+= fsum (* f32 33.0))
    (+= fsum (* f33 34.0))
    (+= fsum (* f34 35.0))
    (+= fsum (* f35 36.0))
    (+= fsum (* f36 37.0))
    (+= fsum (* f37 38.0))
    (+= fsum (* f38 39.0))
    (+= fsum (* f39 40.0))
  )
  (print fsum)
)

(fn-do + poke _
  (let x 1)
  (+= x 1)
)
```

```output
67035
```

### regalloc scratch classes: float and integer pressure coexist across one call

```brix
(main
  (let f0 0.25)
  (let f1 1.25)
  (let f2 2.25)
  (let f3 3.25)
  (let f4 4.25)
  (let f5 5.25)
  (let f6 6.25)
  (let f7 7.25)
  (let f8 8.25)
  (let f9 9.25)
  (let f10 10.25)
  (let f11 11.25)
  (let f12 12.25)
  (let f13 13.25)
  (let f14 14.25)
  (let f15 15.25)
  (let f16 16.25)
  (let f17 17.25)
  (let f18 18.25)
  (let f19 19.25)
  (let f20 20.25)
  (let f21 21.25)
  (let f22 22.25)
  (let f23 23.25)
  (let f24 24.25)
  (let f25 25.25)
  (let f26 26.25)
  (let f27 27.25)
  (let f28 28.25)
  (let f29 29.25)
  (let f30 30.25)
  (let f31 31.25)
  (let f32 32.25)
  (let f33 33.25)
  (let f34 34.25)
  (let f35 35.25)
  (let f36 36.25)
  (let f37 37.25)
  (let f38 38.25)
  (let f39 39.25)
  (let i0 1)
  (let i1 2)
  (let i2 3)
  (let i3 4)
  (let i4 5)
  (let i5 6)
  (let i6 7)
  (let i7 8)
  (let i8 9)
  (let i9 10)
  (let i10 11)
  (let i11 12)
  (let i12 13)
  (let i13 14)
  (let i14 15)
  (let i15 16)
  (let i16 17)
  (let i17 18)
  (let i18 19)
  (let i19 20)
  (let i20 21)
  (let i21 22)
  (let i22 23)
  (let i23 24)
  (let i24 25)
  (let i25 26)
  (let i26 27)
  (let i27 28)
  (let i28 29)
  (let i29 30)
  (let i30 31)
  (let i31 32)
  (let i32 33)
  (let i33 34)
  (call poke)
  (let fsum 0.0)
  (+= fsum (* f0 1.0))
  (+= fsum (* f1 2.0))
  (+= fsum (* f2 3.0))
  (+= fsum (* f3 4.0))
  (+= fsum (* f4 5.0))
  (+= fsum (* f5 6.0))
  (+= fsum (* f6 7.0))
  (+= fsum (* f7 8.0))
  (+= fsum (* f8 9.0))
  (+= fsum (* f9 10.0))
  (+= fsum (* f10 11.0))
  (+= fsum (* f11 12.0))
  (+= fsum (* f12 13.0))
  (+= fsum (* f13 14.0))
  (+= fsum (* f14 15.0))
  (+= fsum (* f15 16.0))
  (+= fsum (* f16 17.0))
  (+= fsum (* f17 18.0))
  (+= fsum (* f18 19.0))
  (+= fsum (* f19 20.0))
  (+= fsum (* f20 21.0))
  (+= fsum (* f21 22.0))
  (+= fsum (* f22 23.0))
  (+= fsum (* f23 24.0))
  (+= fsum (* f24 25.0))
  (+= fsum (* f25 26.0))
  (+= fsum (* f26 27.0))
  (+= fsum (* f27 28.0))
  (+= fsum (* f28 29.0))
  (+= fsum (* f29 30.0))
  (+= fsum (* f30 31.0))
  (+= fsum (* f31 32.0))
  (+= fsum (* f32 33.0))
  (+= fsum (* f33 34.0))
  (+= fsum (* f34 35.0))
  (+= fsum (* f35 36.0))
  (+= fsum (* f36 37.0))
  (+= fsum (* f37 38.0))
  (+= fsum (* f38 39.0))
  (+= fsum (* f39 40.0))
  (let isum 0)
  (+= isum (* i0 1))
  (+= isum (* i1 2))
  (+= isum (* i2 3))
  (+= isum (* i3 4))
  (+= isum (* i4 5))
  (+= isum (* i5 6))
  (+= isum (* i6 7))
  (+= isum (* i7 8))
  (+= isum (* i8 9))
  (+= isum (* i9 10))
  (+= isum (* i10 11))
  (+= isum (* i11 12))
  (+= isum (* i12 13))
  (+= isum (* i13 14))
  (+= isum (* i14 15))
  (+= isum (* i15 16))
  (+= isum (* i16 17))
  (+= isum (* i17 18))
  (+= isum (* i18 19))
  (+= isum (* i19 20))
  (+= isum (* i20 21))
  (+= isum (* i21 22))
  (+= isum (* i22 23))
  (+= isum (* i23 24))
  (+= isum (* i24 25))
  (+= isum (* i25 26))
  (+= isum (* i26 27))
  (+= isum (* i27 28))
  (+= isum (* i28 29))
  (+= isum (* i29 30))
  (+= isum (* i30 31))
  (+= isum (* i31 32))
  (+= isum (* i32 33))
  (+= isum (* i33 34))
  (print fsum)
  (print isum)
)

(fn-do + poke _
  (let x 1)
  (+= x 1)
)
```

```output
21525
13685
```

### regalloc: a recursive call that swaps or rotates its own arguments

```brix
(main
  (print (call swap 10 3 0))
  (print (call swap 10 3 1))
  (print (call swap 10 3 2))
  (print (call swap-float 10.0 3.5 1))
  (print (call swap-float 10.0 3.5 2))
  (print (call rotate 1 2 3 0))
  (print (call rotate 1 2 3 1))
  (print (call rotate 1 2 3 2))
  (print (call rotate 1 2 3 3))
)

(fn-do + swap I64
  (param x I64)
  (param y I64)
  (param depth I64)
  (return-if (- x y) (if (== depth 0)))
  (return (+ 1000 (call swap y x (- depth 1))))
)

(fn-do + swap-float F64
  (param x F64)
  (param y F64)
  (param depth I64)
  (return-if (- x y) (if (== depth 0)))
  (return (+ 1000.0 (call swap-float y x (- depth 1))))
)

(fn-do + rotate I64
  (param x I64)
  (param y I64)
  (param z I64)
  (param depth I64)
  (return-if (+ (* x 100) (* y 10) z) (if (== depth 0)))
  (return (+ 1000 (call rotate z x y (- depth 1))))
)
```

```output
7
993
2007
993.5
2006.5
123
1312
2231
3123
```

### frame coloring: large tuple locals in exclusive, sequential and overlapping scopes

```brix
(main
  (print (call single))
  (print (call single-managed))
  (print (call exclusive true))
  (print (call exclusive false))
  (print (call sequential))
  (print (call managed true))
  (print (call managed false))
  (print (call overlapping 4))
)

(blank)
(type-line + Big (is (tuple (: a U64) (: b U64) (: c U64) (: d U64) (: e U64) (: f U64) (: g U64) (: h U64))))
(type-line + Text (is (tuple (: a String) (: b String) (: c String) (: d String) (: e String) (: f String) (: g String) (: h String))))

(fn-do _ exclusive U64
  (param flag Bool)
  (if flag
    (let local (call Big 1 2 3 4 5 6 7 8))
    (return (. local a))
    (else
      (let local (call Big 8 7 6 5 4 3 2 1))
      (return (. local a))
    )
  )
)

(fn-do _ sequential U64
  (let a (call Big 1 2 3 4 5 6 7 8))
  (let result (. a a))
  (let b (call Big 2 3 4 5 6 7 8 9))
  (+= result (. b b))
  (let c (call Big 3 4 5 6 7 8 9 10))
  (return (+ result (. c c)))
)

(fn-do _ managed String
  (param flag Bool)
  (if flag
    (let local (call Text "a" "b" "c" "d" "e" "f" "g" "h"))
    (return (. local a))
    (else
      (let local (call Text "h" "g" "f" "e" "d" "c" "b" "a"))
      (return (. local b))
    )
  )
)

(fn-do _ single U64
  (let local (call Big 1 2 3 4 5 6 7 8))
  (return (. local a))
)

(fn-do _ single-managed String
  (let local (call Text "a" "b" "c" "d" "e" "f" "g" "h"))
  (return (. local a))
)

(fn-do _ overlapping U64
  (param count U64)
  (let total 0u64)
  (let i 0u64)
  (while (< i count)
    (let first (call Big i 2 3 4 5 6 7 8))
    (let second (call Big 10 i 30 40 50 60 70 80))
    (+= total (+ (. first a) (. second b) (. first h) (. second h)))
    (+= i 1)
  )
  (return total)
)
```

```output
1
a
1
8
9
a
g
364
```

### float copies: a loop that rewrites the float fields of each list element keeps them in float registers and leaves its receiver and argument intact

```brix
(main
  (let holder (call Holder))
  (+= (. holder items) (call Item 1.5 2.5 3.5 4.5 5.5))
  (+= (. holder items) (call Item 10.5 20.5 30.5 40.5 50.5))
  (let shifter (call Shifter))
  (call (. shifter shift) holder 1.0)
  (print (. holder label))
  (print (. shifter shifts))
  (for (in item (. holder items))
    (print (str (. item a) " " (. item b) " " (. item c) " " (. item d) " " (. item e)))
  )
)

(type + Item (is Tuple)
  (prop + a F32)
  (prop + b F32)
  (prop + c F32)
  (prop + d F32)
  (prop + e F32)
)

(type + Holder
  (prop + items (list Item) (= (call (of List Item))))
  (prop + label String (= "holder"))
)

(type + Shifter
  (prop + shifts Index (= 0))
  (fn-do + shift _
    (param holder Holder)
    (param wide Float)
    (let delta (as wide F32))
    (let index Size)
    (while (< index (. holder items length))
      (let item ([] (. holder items) index))
      (= ([] (. holder items) index) (call Item (+ (. item a) delta) (. item b) (. item c) (. item d) (. item e)))
      (+= index 1)
    )
    (+= shifts 1)
  )
)
```

```output
holder
1
2.5 2.5 3.5 4.5 5.5
11.5 20.5 30.5 40.5 50.5
```

### regalloc vec128: more live lane values than registers with fma and select

```brix
(import /core/lanes)
(import /core/intrinsics)

(main
  (let v0 (call F32x4 1.0f32 2.0f32 3.0f32 4.0f32))
  (let v1 (+ v0 1.0f32))
  (let v2 (+ v1 1.0f32))
  (let v3 (+ v2 1.0f32))
  (let v4 (+ v3 1.0f32))
  (let v5 (+ v4 1.0f32))
  (let v6 (+ v5 1.0f32))
  (let v7 (+ v6 1.0f32))
  (let v8 (+ v7 1.0f32))
  (let v9 (+ v8 1.0f32))
  (let v10 (+ v9 1.0f32))
  (let v11 (+ v10 1.0f32))
  (let v12 (+ v11 1.0f32))
  (let v13 (+ v12 1.0f32))
  (let v14 (+ v13 1.0f32))
  (let v15 (+ v14 1.0f32))
  (let v16 (+ v15 1.0f32))
  (let v17 (+ v16 1.0f32))
  (let v18 (+ v17 1.0f32))
  (let v19 (+ v18 1.0f32))
  (let v20 (+ v19 1.0f32))
  (let v21 (+ v20 1.0f32))
  (let v22 (+ v21 1.0f32))
  (let v23 (+ v22 1.0f32))
  (let v24 (+ v23 1.0f32))
  (let v25 (+ v24 1.0f32))
  (let v26 (+ v25 1.0f32))
  (let v27 (+ v26 1.0f32))
  (let v28 (+ v27 1.0f32))
  (let v29 (+ v28 1.0f32))
  (let v30 (+ v29 1.0f32))
  (let v31 (+ v30 1.0f32))
  (let v32 (+ v31 1.0f32))
  (let v33 (+ v32 1.0f32))
  (let v34 (+ v33 1.0f32))
  (let v35 (+ v34 1.0f32))
  (let m (call Mask32x4 true false true false))
  (let acc (call F32x4 0.0f32))
  (for (in i (..< 0 3))
    (+= v0 0.5f32)
    (+= v35 0.5f32)
    (let f (call fma v0 v17 v35))
    (let s (call select m v1 v34))
    (+= acc (+ f s v2 v3 v4 v5 v6 v7 v8 v9 v10 v11 v12 v13 v14 v15 v16 v18 v19 v20 v21 v22 v23 v24 v25 v26 v27 v28 v29 v30 v31 v32 v33))
  )
  (print (. acc sum))
)
```

```output
8982
```

### regalloc vec128: lane values survive repeated calls

```brix
(import /core/lanes)

(fn-do + touch-vecs F32x4
  (param x F32x4)
  (let a (+ x (call F32x4 1.0f32 2.0f32 3.0f32 4.0f32)))
  (let b (* a 2.0f32))
  (return (- b x))
)

(main
  (let v0 (call F32x4 1.0f32))
  (let v1 (call F32x4 2.0f32))
  (let v2 (call F32x4 3.0f32))
  (let v3 (call F32x4 4.0f32))
  (let v4 (call F32x4 5.0f32))
  (let v5 (call F32x4 6.0f32))
  (let v6 (call F32x4 7.0f32))
  (let v7 (call F32x4 8.0f32))
  (let v8 (call F32x4 9.0f32))
  (let v9 (call F32x4 10.0f32))
  (let v10 (call F32x4 11.0f32))
  (let v11 (call F32x4 12.0f32))
  (let total (call F32x4 0.0f32))
  (for (in i (..< 0 4))
    (let r (call touch-vecs v0))
    (+= v0 1.0f32)
    (+= v1 1.0f32)
    (+= v2 1.0f32)
    (+= v3 1.0f32)
    (+= v4 1.0f32)
    (+= v5 1.0f32)
    (+= v6 1.0f32)
    (+= v7 1.0f32)
    (+= v8 1.0f32)
    (+= v9 1.0f32)
    (+= v10 1.0f32)
    (+= v11 1.0f32)
    (+= total (+ r v0 v1 v2 v3 v4 v5 v6 v7 v8 v9 v10 v11))
  )
  (print (. total sum))
)
```

```output
1848
```

### regalloc vec128: lane swaps and rotations in loops

```brix
(import /core/lanes)

(main
  (let a (call F32x4 1.0f32 2.0f32 3.0f32 4.0f32))
  (let b (call F32x4 5.0f32 6.0f32 7.0f32 8.0f32))
  (let c (call F32x4 9.0f32 10.0f32 11.0f32 12.0f32))
  (let x (call I64x2 10 20))
  (let y (call I64x2 30 40))
  (for (in i (..< 0 7))
    (let next-a b)
    (let next-b c)
    (let next-c (+ a 1.0f32))
    (= a next-a)
    (= b next-b)
    (= c next-c)
    (let tmp x)
    (= x (+ y 1))
    (= y tmp)
  )
  (print a)
  (print b)
  (print c)
  (print x)
  (print y)
)
```

```output
(7, 8, 9, 10)
(11, 12, 13, 14)
(4, 5, 6, 7)
(34, 44)
(13, 23)
```

### regalloc: spilled move resets per-instruction reload tracking

```brix
(import /core/intrinsics)

(type + Point3F (is Tuple)
  (prop + x F32)
  (prop + y F32)
  (prop + z F32)
)

(fn-do + compute-bounds (tuple F32 F32 F32 F32 F32 F32)
  (param pts (of Array Point3F))
  (let first ([] pts 0))
  (let min-x (. first x))
  (let min-y (. first y))
  (let min-z (. first z))
  (let max-x min-x)
  (let max-y min-y)
  (let max-z min-z)
  (for-all (in p pts)
    (= min-x (call min min-x (. p x)))
    (= min-y (call min min-y (. p y)))
    (= min-z (call min min-z (. p z)))
    (= max-x (call max max-x (. p x)))
    (= max-y (call max max-y (. p y)))
    (= max-z (call max max-z (. p z)))
  )
  (return (tuple min-x min-y min-z max-x max-y max-z))
)

(main
  (let pts (call (of Array Point3F) 12))
  (for (in i (..< 0 12))
    (let px (+ 100.0f32 (as i F32)))
    (let py (- -50.0f32 (as i F32)))
    (let pz (+ 10.0f32 (as (% i 3) F32)))
    (= ([] pts i) (call Point3F px py pz))
  )
  (let (tuple min-x min-y min-z max-x max-y max-z) (call compute-bounds pts))
  (print (str min-x " " min-y " " min-z " " max-x " " max-y " " max-z))
)
```

```output
100 -61 10 111 -50 12
```

### regalloc: paired loads and post-index writeback preserve values under heavy register pressure

```brix
(type + QuadI64 (is Struct)
  (prop + a I64)
  (prop + b I64)
  (prop + c I64)
  (prop + d I64)
)

(type + QuadF64 (is Struct)
  (prop + a F64)
  (prop + b F64)
  (prop + c F64)
  (prop + d F64)
)

(fn-do + mix-quads I64
  (param src-i (of Array QuadI64))
  (param dst-i (of Array QuadI64))
  (param src-f (of Array QuadF64))
  (param dst-f (of Array QuadF64))
  (let g0 1i64)
  (let g1 2i64)
  (let g2 3i64)
  (let g3 4i64)
  (let g4 5i64)
  (let g5 6i64)
  (let g6 7i64)
  (let g7 8i64)
  (let g8 9i64)
  (let g9 10i64)
  (let g10 11i64)
  (let g11 12i64)
  (let g12 13i64)
  (let g13 14i64)
  (let g14 15i64)
  (let g15 16i64)
  (let g16 17i64)
  (let g17 18i64)
  (let g18 19i64)
  (let g19 20i64)
  (let f0 1.0)
  (let f1 2.0)
  (let f2 3.0)
  (let f3 4.0)
  (let f4 5.0)
  (let f5 6.0)
  (let f6 7.0)
  (let f7 8.0)
  (let f8 9.0)
  (let f9 10.0)
  (let f10 11.0)
  (let f11 12.0)
  (let f12 13.0)
  (let f13 14.0)
  (let f14 15.0)
  (let f15 16.0)
  (let f16 17.0)
  (let f17 18.0)
  (let f18 19.0)
  (let f19 20.0)
  (let f20 21.0)
  (let f21 22.0)
  (let f22 23.0)
  (let f23 24.0)
  (for (in i (..< 0 (. src-i length)))
    (let qi ([] src-i i))
    (let qf ([] src-f i))
    (let na (+ (. qi a) g0 g10))
    (let nb (+ (. qi b) g1 g11))
    (let nc (+ (. qi c) g2 g12))
    (let nd (+ (. qi d) g3 g13))
    (= ([] dst-i i) (call QuadI64 na nb nc nd))
    (+= g0 (. qi a))
    (+= g1 (. qi b))
    (+= g2 (. qi c))
    (+= g3 (. qi d))
    (+= g4 na)
    (+= g5 nb)
    (+= g6 nc)
    (+= g7 nd)
    (+= g8 (+ (. qi a) (. qi c)))
    (+= g9 (+ (. qi b) (. qi d)))
    (+= g10 1)
    (+= g11 1)
    (+= g12 1)
    (+= g13 1)
    (+= g14 (- (. qi b) (. qi a)))
    (+= g15 (- (. qi d) (. qi c)))
    (+= g16 (+ (. qi a) (. qi d)))
    (+= g17 (+ (. qi b) (. qi c)))
    (+= g18 (* (. qi a) 2))
    (+= g19 (* (. qi d) 2))
    (let fa (+ (. qf a) f0 f12))
    (let fb (+ (. qf b) f1 f13))
    (let fc (+ (. qf c) f2 f14))
    (let fd (+ (. qf d) f3 f15))
    (= ([] dst-f i) (call QuadF64 fa fb fc fd))
    (+= f0 (. qf a))
    (+= f1 (. qf b))
    (+= f2 (. qf c))
    (+= f3 (. qf d))
    (+= f4 fa)
    (+= f5 fb)
    (+= f6 fc)
    (+= f7 fd)
    (+= f8 (+ (. qf a) (. qf b)))
    (+= f9 (+ (. qf c) (. qf d)))
    (+= f10 (+ (. qf a) (. qf c)))
    (+= f11 (+ (. qf b) (. qf d)))
    (+= f12 0.5)
    (+= f13 0.5)
    (+= f14 0.5)
    (+= f15 0.5)
    (+= f16 (- (. qf b) (. qf a)))
    (+= f17 (- (. qf d) (. qf c)))
    (+= f18 (+ (. qf a) (. qf d)))
    (+= f19 (+ (. qf b) (. qf c)))
    (+= f20 (* (. qf a) 2.0))
    (+= f21 (* (. qf b) 2.0))
    (+= f22 (* (. qf c) 2.0))
    (+= f23 (* (. qf d) 2.0))
  )
  (let gsum (+ (+ (+ (+ g0 g1) (+ g2 g3)) (+ (+ g4 g5) (+ g6 g7))) (+ (+ (+ g8 g9) (+ g10 g11)) (+ (+ g12 g13) (+ g14 g15))) (+ (+ g16 g17) (+ g18 g19))))
  (let fsum (+ (+ (+ (+ f0 f1) (+ f2 f3)) (+ (+ f4 f5) (+ f6 f7))) (+ (+ (+ f8 f9) (+ f10 f11)) (+ (+ f12 f13) (+ f14 f15))) (+ (+ (+ f16 f17) (+ f18 f19)) (+ (+ f20 f21) (+ f22 f23)))))
  (return (+ gsum (as fsum I64)))
)

(main
  (let n 70)
  (let src-i (call (of Array QuadI64) n))
  (let dst-i (call (of Array QuadI64) n))
  (let src-f (call (of Array QuadF64) n))
  (let dst-f (call (of Array QuadF64) n))
  (for (in i (..< 0 n))
    (= ([] src-i i) (call QuadI64 (+ (* i 4) 1) (+ (* i 4) 2) (+ (* i 4) 3) (+ (* i 4) 4)))
    (= ([] src-f i) (call QuadF64 (as (+ i 1) F64) (as (+ i 2) F64) (as (+ i 3) F64) (as (+ i 4) F64)))
  )
  (let total (call mix-quads src-i dst-i src-f dst-f))
  (let d0 ([] dst-i 0))
  (let dlast ([] dst-i (- n 1)))
  (let f0 ([] dst-f 0))
  (let flast ([] dst-f (- n 1)))
  (let ok true)
  (if (or (!= (. d0 a) 13) (!= (. d0 b) 16) (!= (. d0 c) 19) (!= (. d0 d) 22))
    (= ok false)
  )
  (if (or (!= (as (. f0 a) I64) 15) (!= (as (. f0 b) I64) 18) (!= (as (. f0 c) I64) 21) (!= (as (. f0 d) I64) 24))
    (= ok false)
  )
  (let s0 0i64)
  (for (in k (..< 0 (- n 1)))
    (+= s0 (+ (* k 4) 1))
  )
  (let want-last-a (+ (+ (* (- n 1) 4) 1) (+ 1 s0) (+ 11 (- n 1))))
  (if (!= (. dlast a) want-last-a)
    (= ok false)
  )
  (let fs0 0.0)
  (for (in k (..< 0 (- n 1)))
    (+= fs0 (as (+ k 1) F64))
  )
  (let want-flast-a (+ (as n F64) (+ 1.0 fs0) (+ 13.0 (* 0.5 (as (- n 1) F64)))))
  (if (!= (. flast a) want-flast-a)
    (= ok false)
  )
  (print ok)
  (print (> total 0))
)
```

```output
true
true
```

### regalloc: large tuple paired stores under full GPR pressure keep address scratch separate from spill reloads

```brix
(type _ Pair (is Tuple)
  (prop + low I64 (= 0))
  (prop + high I64 (= 0))
)

(type _ Flags8 (is Tuple)
  (prop + b0 Bool (= false))
  (prop + b1 Bool (= false))
  (prop + b2 Bool (= false))
  (prop + b3 Bool (= false))
  (prop + b4 Bool (= false))
  (prop + b5 Bool (= false))
  (prop + b6 Bool (= false))
  (prop + b7 Bool (= false))
)

(type _ Eight (is Tuple)
  (prop + p0 Pair (= (call Pair)))
  (prop + p1 Pair (= (call Pair)))
  (prop + p2 Pair (= (call Pair)))
  (prop + p3 Pair (= (call Pair)))
)

(type _ BigSpec (is Tuple)
  (prop + name String (= "init"))
  (prop + f0 Flags8 (= (call Flags8)))
  (prop + f1 Flags8 (= (call Flags8)))
  (prop + f2 Flags8 (= (call Flags8)))
  (prop + f3 Flags8 (= (call Flags8)))
  (prop + a Eight (= (call Eight)))
  (prop + b Eight (= (call Eight)))
  (prop + c Eight (= (call Eight)))
  (prop + d Eight (= (call Eight)))
  (prop + source String (= ""))
)

(type _ Pad64 (is Tuple)
  (prop + x0 F64 (= 0.0))
  (prop + x1 F64 (= 0.0))
  (prop + x2 F64 (= 0.0))
  (prop + x3 F64 (= 0.0))
  (prop + x4 F64 (= 0.0))
  (prop + x5 F64 (= 0.0))
  (prop + x6 F64 (= 0.0))
  (prop + x7 F64 (= 0.0))
)

(type _ Pad256 (is Tuple)
  (prop + a Pad64 (= (call Pad64)))
  (prop + b Pad64 (= (call Pad64)))
  (prop + c Pad64 (= (call Pad64)))
  (prop + d Pad64 (= (call Pad64)))
)

(type _ Pad1024 (is Tuple)
  (prop + a Pad256 (= (call Pad256)))
  (prop + b Pad256 (= (call Pad256)))
  (prop + c Pad256 (= (call Pad256)))
  (prop + d Pad256 (= (call Pad256)))
)

(type _ BigProfile (is Tuple)
  (prop + tag I64 (= 0))
  (prop + p0 Pad1024 (= (call Pad1024)))
  (prop + p1 Pad1024 (= (call Pad1024)))
  (prop + p2 Pad1024 (= (call Pad1024)))
)

(type _ Context (is Tuple)
  (prop + profile BigProfile (= (call BigProfile)))
  (prop + supplied BigProfile (= (call BigProfile)))
)

(type _ Gen (is Interface)
  (fn-expr + check-value I64 :get)
)

(type _ Holder (is Tuple)
  (implements Gen)
  (prop + spec BigSpec)
  (prop + tag I64 (= 1))
  (fn-expr + check-value I64 :get
    (+ (. spec a p0 high) (. spec a p1 high))
  )
)

(type _ Plan (is Tuple)
  (prop + generator Gen)
  (prop + profile BigProfile)
)

(fn-do _ sheet BigProfile
  (param spec BigSpec)
  (param base BigProfile)
  (param supplied BigProfile)
  (let p base)
  (if (== (. spec name) "never")
    (= p supplied)
  )
  (= p (= (. p tag) (+ (. spec a p0 low) (. spec d p3 high))))
  (return p)
)

(fn-do _ plan-named Plan
  (param name String)
  (param given BigSpec)
  (param context Context)
  (let spec given)
  (if (== name "changed")
    (= spec (= (. spec name) "Y"))
  )
  (return (call Plan (call Holder spec) (call sheet spec (. context profile) (. context supplied))))
)

(fn-expr _ sample-spec BigSpec
  (call BigSpec
    (block
      (:name "base")
      (:a (call Eight (call Pair 10 13) (call Pair 4 6) (call Pair 20 21) (call Pair 22 23)))
      (:b (call Eight (call Pair 30 31) (call Pair 32 33) (call Pair 34 35) (call Pair 36 37)))
      (:c (call Eight (call Pair 40 41) (call Pair 42 43) (call Pair 44 45) (call Pair 46 47)))
      (:d (call Eight (call Pair 50 51) (call Pair 52 53) (call Pair 54 55) (call Pair 56 57)))
    )
  )
)

(main
  (for (in name (list "kept" "changed"))
    (let context (call Context))
    (let plan (call plan-named name (call sample-spec) context))
    (let s (. (as (. plan generator) Holder) spec))
    (print (str name " " (. s name) " a0=" (. s a p0 low) "-" (. s a p0 high) " a1=" (. s a p1 low) "-" (. s a p1 high) " b0=" (. s b p0 low) "-" (. s b p0 high) " c0=" (. s c p0 low) "-" (. s c p0 high) " d3=" (. s d p3 low) "-" (. s d p3 high) " tag=" (. plan profile tag)))
  )
)
```

```output
kept base a0=10-13 a1=4-6 b0=30-31 c0=40-41 d3=56-57 tag=67
changed Y a0=10-13 a1=4-6 b0=30-31 c0=40-41 d3=56-57 tag=67
```
