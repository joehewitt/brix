# Operators

Operator and conversion errors name the operator and the types involved

### binary operator

```brix crash
(main
  (print (- "a" 1))
)
```

```output
Exception: Operator "-" is not defined for String and I64
<no file:3>
      (print (- "a" 1))
             ^^^^^^^^^
```

### unary operator

```brix crash
(main
  (print (- "a"))
)
```

```output
Exception: Operator "-" is not defined for String
<no file:3>
      (print (- "a"))
             ^^^^^^^
```

### compound assignment

```brix crash
(main
  (let items (list 1))
  (+= items (call Pair 1 2))
)

(type + Pair (is Tuple)
  (prop + x I32)
  (prop + y I32)
)
```

```output
Exception: Operator "+=" is not defined for [I64] and Pair
<no file:4>
      (+= items (call Pair 1 2))
      ^^^^^^^^^^^^^^^^^^^^^^^^^^
```

### function value as an operand

```brix crash
(main
  (print (not (. (call Box) is-empty)))
)

(type + Box
  (fn-expr + is-empty Bool
    (param strict Bool)
    strict
  )
)
```

```output
Exception: Operator "!" is not defined for function is-empty; it is a function, so call it first
<no file:3>
      (print (not (. (call Box) is-empty)))
             ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^
```

### stream tested as a condition

```brix compile-error
(main
  (call tested-by-if)
  (print (call tested-by-if-expr))
  (call tested-by-return-if)
  (call tested-by-when)
  (print (call tested-by-not))
  (print (call tested-by-and))
  (print (call tested-by-or))
)

(fn-do _ small _
  (param items (list Int))
  (for (in item items)
    (yield (< item 3))
  )
)

(fn-do _ tested-by-if Void
  (if (call small (list 1 2))
    (print "small")
  )
)

(fn-do _ tested-by-if-expr String
  (return (if-expr (call small (list 1 2)) "yes" "no"))
)

(fn-do _ tested-by-return-if Void
  (return-if (if (call small (list 1 2))))
  (print "large")
)

(fn-do _ tested-by-when Void
  (for (in item (list 1 2) (when (call small (list 1 2))))
    (print item)
  )
)

(fn-do _ tested-by-not Bool
  (return (not (call small (list 1 2))))
)

(fn-do _ tested-by-and Bool
  (return (and true (call small (list 1 2))))
)

(fn-do _ tested-by-or Bool
  (return (or (call small (list 1 2)) false))
)
```

```output
Exception: Generator'Bool has no truth to test; read the values it gives instead, as in "(?? (<- (call small (list 1 2))) false)" for the first
<no file:20>
      (if (call small (list 1 2))
          ^^^^^^^^^^^^^^^^^^^^^^^

Exception: Generator'Bool has no truth to test; read the values it gives instead, as in "(?? (<- (call small (list 1 2))) false)" for the first
<no file:26>
      (return (if-expr (call small (list 1 2)) "yes" "no"))
                       ^^^^^^^^^^^^^^^^^^^^^^^

Exception: Generator'Bool has no truth to test; read the values it gives instead, as in "(?? (<- (call small (list 1 2))) false)" for the first
<no file:30>
      (return-if (if (call small (list 1 2))))
                     ^^^^^^^^^^^^^^^^^^^^^^^

Exception: Generator'Bool has no truth to test; read the values it gives instead, as in "(?? (<- (call small (list 1 2))) false)" for the first
<no file:35>
      (for (in item (list 1 2) (when (call small (list 1 2))))
                                     ^^^^^^^^^^^^^^^^^^^^^^^

Exception: Generator'Bool has no truth to test; read the values it gives instead, as in "(?? (<- (call small (list 1 2))) false)" for the first
<no file:41>
      (return (not (call small (list 1 2))))
                   ^^^^^^^^^^^^^^^^^^^^^^^

Exception: Generator'Bool has no truth to test; read the values it gives instead, as in "(?? (<- (call small (list 1 2))) false)" for the first
<no file:45>
      (return (and true (call small (list 1 2))))
                        ^^^^^^^^^^^^^^^^^^^^^^^

Exception: Generator'Bool has no truth to test; read the values it gives instead, as in "(?? (<- (call small (list 1 2))) false)" for the first
<no file:49>
      (return (or (call small (list 1 2)) false))
                  ^^^^^^^^^^^^^^^^^^^^^^^
```

### uncalled method compared

```brix crash
(main
  (let left ([] Byte 1))
  (let right ([] Byte 1))
  (print (== (. left slice-string) (. right slice-string)))
)
```

```output
Exception: A comparison cannot take function slice-string; call it first, as in "(call (. left slice-string))"
<no file:5>
      (print (== (. left slice-string) (. right slice-string)))
                 ^^^^^^^^^^^^^^^^^^^^^
```

### explicit cast

```brix crash
(main
  (print (as (call Pair 1 2) I32))
)

(type + Pair (is Tuple)
  (prop + x I32)
  (prop + y I32)
)
```

```output
Exception: Pair cannot be cast to I32; there is no conversion between them
<no file:3>
      (print (as (call Pair 1 2) I32))
             ^^^^^^^^^^^^^^^^^^^^^^^^
```

### cast between arrays of items of different sizes

```brix crash
(main
  (let small ([] I32 2))
  (print (. (as small ([] I64)) length))
)
```

```output
Exception: Array'I32 cannot be cast to Array'I64; their items are 4 and 8 bytes, and a cast keeps the count of items
<no file:4>
      (print (. (as small ([] I64)) length))
                ^^^^^^^^^^^^^^^^^^^
```

### implicit conversion

```brix crash
(main
  (let box (call Box))
  (= (. box count) (call Pair 1 2))
)

(type + Box
  (prop + count _ (= 0))
)

(type + Pair (is Tuple)
  (prop + x I32)
  (prop + y I32)
)
```

```output
Exception: Expected I64 here, but this is Pair, and there is no conversion between them
<no file:4>
      (= (. box count) (call Pair 1 2))
      ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^
```

### optional value used as its value

```brix crash
(main
  (let maybe (? I32) 4)
  (let count I32 maybe)
)
```

```output
Exception: Expected I32 here, but this is I32?, which may hold nothing; write "(!! maybe)" to unwrap it, or "(?? maybe fallback)" to give a value for nothing
<no file:4>
      (let count I32 maybe)
                 ^^^
```

### number used as text

```brix crash
(main
  (let label String 42)
)
```

```output
Exception: Expected String here, but this is I64, which becomes text only inside a text or a print, or when asked; write "(as 42 String)", or put it in a "(str …)"
<no file:3>
      (let label String 42)
                 ^^^^^^
```

### base class used as a subclass

```brix crash
(main
  (let pet Animal (call Dog))
  (let dog Dog pet)
)

(type + Animal)

(type + Dog (is Animal))
```

```output
Exception: Expected Dog here, but this is Animal, which is not always Dog; match it with "(case (: name Dog) …)", or write "(as pet Dog)"
<no file:4>
      (let dog Dog pet)
               ^^^
```

### float used as an integer

```brix crash
(main
  (let ratio 2.5)
  (let whole I32 ratio)
)
```

```output
Exception: Expected I32 here, but this is F64, which becomes I32 only when asked; write "(as ratio I32)"
<no file:4>
      (let whole I32 ratio)
                 ^^^
```

### number compared with a Bool

```brix crash
(main
  (print (== 1 true))
)
```

```output
Exception: Operator "==" is not defined for I64 and Bool
<no file:3>
      (print (== 1 true))
             ^^^^^^^^^^^
```

### ordering operator on a lane type

```brix crash
(import /core/lanes)

(main
  (let a (call F32x4 1.0f32 2.0f32 3.0f32 4.0f32))
  (let b (call F32x4 2.0f32 2.0f32 2.0f32 2.0f32))
  (print (< a b))
)
```

```output
Exception: Ordering operator '<' is not supported on lane type F32x4; use 'less' for a per-lane mask
<no file:7>
      (print (< a b))
             ^^^^^^^
```

### greater-equal ordering operator on an integer lane type

```brix crash
(import /core/lanes)

(main
  (let a (call I32x4 1i32 2i32 3i32 4i32))
  (print (>= a 2i32))
)
```

```output
Exception: Ordering operator '>=' is not supported on lane type I32x4; use 'greater-equal' for a per-lane mask
<no file:6>
      (print (>= a 2i32))
             ^^^^^^^^^^^
```

### cross-lane-count cast on a lane type

```brix crash
(import /core/lanes)

(main
  (let a (call F32x4 1.0f32 2.0f32 3.0f32 4.0f32))
  (print (as a F64x2))
)
```

```output
Exception: F32x4 cannot be cast to F64x2; there is no conversion between them
<no file:6>
      (print (as a F64x2))
             ^^^^^^^^^^^^
```

### non-constant lane index

```brix crash
(import /core/lanes)

(main
  (let a (call F32x4 1.0f32 2.0f32 3.0f32 4.0f32))
  (let k 1)
  (print ([] a k))
)
```

```output
Exception: Lane index must be a compile-time constant integer
<no file:7>
      (print ([] a k))
                   ^
```

### out-of-range lane index

```brix crash
(import /core/lanes)

(main
  (let a (call F32x4 1.0f32 2.0f32 3.0f32 4.0f32))
  (print ([] a 4))
)
```

```output
Exception: Lane index 4 is out of range for F32x4 (0..3)
<no file:6>
      (print ([] a 4))
                   ^
```

### mutating a lane element

```brix crash
(import /core/lanes)

(main
  (let a (call F32x4 1.0f32 2.0f32 3.0f32 4.0f32))
  (= ([] a 0) 9.0f32)
)
```

```output
Exception: Lane type F32x4 is immutable; construct a new value instead
<no file:6>
      (= ([] a 0) 9.0f32)
         ^^^^^^^^
```

### bare value after is and is-not

```brix compile-error
(main
  (print (call same-text "a"))
  (print (call other-text "a"))
  (print (call same-number 42))
  (print (call same-local "a" "b"))
  (print (call is-nothing null))
)

(fn-expr _ same-text Bool
  (param word String)
  (is word "a")
)

(fn-expr _ other-text Bool
  (param word String)
  (is-not word "a")
)

(fn-expr _ same-number Bool
  (param count Int)
  (is count 42)
)

(fn-expr _ same-local Bool
  (param word String)
  (param other String)
  (is word other)
)

(fn-expr _ is-nothing Bool
  (param maybe (? Int))
  (is maybe null)
)
```

```output
Exception: "is" tests a type, union case, or pattern, not a value; compare values with "(== a b)", or check several with "(has (list a b) value)"
<no file:12>
      (is word "a")
               ^^^

Exception: "is-not" tests a type, union case, or pattern, not a value; compare values with "(!= a b)", or check several with "(has-not (list a b) value)"
<no file:17>
      (is-not word "a")
                   ^^^

Exception: "is" tests a type, union case, or pattern, not a value; compare values with "(== a b)", or check several with "(has (list a b) value)"
<no file:22>
      (is count 42)
                ^^

Exception: "is" tests a type, union case, or pattern, not a value; compare values with "(== a b)", or check several with "(has (list a b) value)"
<no file:28>
      (is word other)
               ^^^^^

Exception: "is" tests a type, union case, or pattern, not a value; compare values with "(== a b)", or check several with "(has (list a b) value)"
<no file:33>
      (is maybe null)
                ^^^^
```
