# For-all

Compile-time rules enforced on `for-all` loops and their transitive `@inline` helpers.

## Unsupported sources

### iterating a List

```brix compile-error
(main
  (let xs (list 1 2 3))
  (let total 0)
  (for-all (in x xs)
    (+= total x)
  )
)
```

```output
Exception: for-all cannot iterate over List'I64'GCBacking; use a table, span, table column, array, or integer range: main (for-all) → xs
<no file:5>
      (for-all (in x xs)
                     ^^
```

### iterating a Map

```brix compile-error
(main
  (let m (call (of Map String I64)))
  (let total 0)
  (for-all (in (tuple k v) m)
    (+= total v)
  )
)
```

```output
Exception: for-all cannot iterate over Map'String'I64'GCBacking; use a table, span, table column, array, or integer range: main (for-all) → m
<no file:5>
      (for-all (in (tuple k v) m)
                               ^
```

### iterating a String

```brix compile-error
(main
  (let total 0)
  (for-all (in c "abc")
    (+= total 1)
  )
)
```

```output
Exception: for-all cannot iterate over String; use a table, span, table column, array, or integer range: main (for-all) → "abc"
<no file:4>
      (for-all (in c "abc")
                     ^^^^^
```

### iterating a float range

```brix compile-error
(main
  (let total 0.0)
  (for-all (in x (..< 0.0 5.0))
    (+= total x)
  )
)
```

```output
Exception: for-all range source must use an integer type, not F64: main (for-all) → (..< 0.0 5.0)
<no file:4>
      (for-all (in x (..< 0.0 5.0))
                     ^^^^^^^^^^^^^
```

### iterating a TableSelection

```brix compile-error
(import /core/table)

(type + Row (is Struct)
  (prop + x F64)
)

(main
  (let t (call (of Table Row) 2))
  (let ids (call (of Array U32) (list 0u32 1u32)))
  (let sel ([] t ids))
  (let total 0.0)
  (for-all (in r sel)
    (+= total (. r x))
  )
)
```

```output
Exception: for-all cannot iterate over TableSelection'Row'U32; use a table, span, table column, array, or integer range: main (for-all) → sel
<no file:13>
      (for-all (in r sel)
                     ^^^
```

## Allocations

### allocating a class instance

```brix compile-error
(type + Box
  (prop + v I64 (= 0))
)

(main
  (for-all (in i (..< 0 4))
    (let b (call Box))
  )
)
```

```output
Exception: cannot allocate inside for-all: main (for-all) → (call Box)
<no file:8>
        (let b (call Box))
               ^^^^^^^^^^
```

### allocating a list literal

```brix compile-error
(main
  (for-all (in i (..< 0 4))
    (let xs (list i 1))
  )
)
```

```output
Exception: cannot allocate inside for-all: main (for-all) → (list i 1)
<no file:4>
        (let xs (list i 1))
                ^^^^^^^^^^
```

### allocating with string interpolation

```brix compile-error
(main
  (for-all (in i (..< 0 4))
    (let s (str "n=" i))
  )
)
```

```output
Exception: cannot allocate inside for-all: main (for-all) → (str "n=" i)
<no file:4>
        (let s (str "n=" i))
               ^^^^^^^^^^^^
```

### allocating transitively inside an inline helper

```brix compile-error
(type + Box
  (prop + v I64 (= 0))
)

(fn-do + make-box I64 @inline
  (param x I64)
  (let b (call Box))
  (return (+ (. b v) x))
)

(main
  (let total 0)
  (for-all (in i (..< 0 4))
    (+= total (call make-box i))
  )
)
```

```output
Exception: cannot allocate inside for-all: main (for-all) → make-box → (call Box)
<no file:8>
      (let b (call Box))
             ^^^^^^^^^^
```

## Calls

### calling a non-inline function

```brix compile-error
(fn-expr + work I64
  (param x I64)
  (+ x 1)
)

(main
  (let total 0)
  (for-all (in i (..< 0 4))
    (+= total (call work i))
  )
)
```

```output
Exception: cannot call non-@inline function 'work' inside for-all: main (for-all) → (call work i)
<no file:10>
        (+= total (call work i))
                  ^^^^^^^^^^^^^
```

### calling a non-inline function through an inline helper

```brix compile-error
(fn-expr + leaf I64
  (param x I64)
  (+ x 1)
)

(fn-expr + wrap I64 @inline
  (param x I64)
  (call leaf x)
)

(main
  (let total 0)
  (for-all (in i (..< 0 4))
    (+= total (call wrap i))
  )
)
```

```output
Exception: cannot call non-@inline function 'leaf' inside for-all: main (for-all) → wrap → (call leaf x)
<no file:9>
      (call leaf x)
      ^^^^^^^^^^^^^
```

### calling a non-inline conversion

```brix compile-error
(type + Meters (is Tuple)
  (prop + v F64)
  (fn-to-expr + F64
    v
  )
)

(main
  (let total 0.0)
  (for-all (in i (..< 0 4))
    (let m (call Meters (as i F64)))
    (+= total (as m F64))
  )
)
```

```output
Exception: cannot call non-@inline conversion inside for-all: main (for-all) → (as m F64)
<no file:13>
        (+= total (as m F64))
                  ^^^^^^^^^^
```

### calling a C function

```brix compile-error
(import /JaCore/tests.h)

(main
  (let total 0)
  (for-all (in i (..< 0 4))
    (+= total (call C:ctest4a))
  )
)
```

```output
Exception: cannot call C function 'C:ctest4a' inside for-all: main (for-all) → (call C:ctest4a)
<no file:7>
        (+= total (call C:ctest4a))
                  ^^^^^^^^^^^^^^^^
```

### calling a virtual interface method

```brix compile-error
(type + Calc (is Interface)
  (fn-expr + step I64
    (param x I64)
  )
)

(type + AddOne
  (implements Calc)
  (fn-expr + step I64 @inline
    (param x I64)
    (+ x 1)
  )
)

(fn-do + run I64
  (param calc Calc)
  (let total 0)
  (for-all (in i (..< 0 4))
    (+= total (call (. calc step) i))
  )
  (return total)
)

(main
  (print (call run (call AddOne)))
)
```

```output
Exception: cannot make a virtual call to 'step' inside for-all: run (for-all) → (call (. calc step) i)
<no file:20>
        (+= total (call (. calc step) i))
                  ^^^^^^^^^^^^^^^^^^^^^^
```

### calling a function value

```brix compile-error
(fn-do + run I64
  (param f (fn-type I64 (param x I64)))
  (let total 0)
  (for-all (in i (..< 0 4))
    (+= total (call f i))
  )
  (return total)
)

(main
  (print (call run (=> (x) (+ x 1))))
)
```

```output
Exception: cannot call a function value inside for-all: run (for-all) → (call f i)
<no file:6>
        (+= total (call f i))
                  ^^^^^^^^^^
```

### creating a closure

```brix compile-error
(main
  (for-all (in i (..< 0 4))
    (let f (=> ((: x I64)) (+ x i)))
  )
)
```

```output
Exception: cannot create a closure inside for-all: main (for-all) → (=> ((: x I64)) (+ x i))
<no file:4>
        (let f (=> ((: x I64)) (+ x i)))
               ^^^^^^^^^^^^^^^^^^^^^^^^
```

### calling a recursive inline function

```brix compile-error
(fn-do + rec I64 @inline
  (param n I64)
  (if (<= n 0)
    (return 0)
  )
  (return (+ n (call rec (- n 1))))
)

(main
  (let total 0)
  (for-all (in i (..< 0 4))
    (+= total (call rec i))
  )
)
```

```output
Exception: cannot call recursive function 'rec' inside for-all: main (for-all) → rec → (call rec (- n 1))
<no file:7>
      (return (+ n (call rec (- n 1))))
                   ^^^^^^^^^^^^^^^^^^
```

### calling a fallible inline function

```brix compile-error
(fn-do + risky I64 (?! IOError) @inline
  (param n I64)
  (return n)
)

(fn-do + run I64 (?! IOError)
  (let total 0)
  (for-all (in i (..< 0 4))
    (+= total (call risky i))
  )
  (return total)
)

(main
  (print (call run))
)
```

```output
Exception: cannot call fallible function 'risky' inside for-all: run (for-all) → (call risky i)
<no file:10>
        (+= total (call risky i))
                  ^^^^^^^^^^^^^^
```

## Writes and aliasing

### writing another table row by index

```brix compile-error
(import /core/table)

(type + Row (is Struct)
  (prop + x F64)
)

(main
  (let t (call (of Table Row) 4))
  (for-all (in i (..< 0 3))
    (= (. ([] t (+ i 1)) x) 1.0)
  )
)
```

```output
Exception: cannot write another row inside for-all: main (for-all) → (= (. ([] t (+ i 1)) x) 1.0)
<no file:11>
        (= (. ([] t (+ i 1)) x) 1.0)
        ^^^^^^^^^^^^^^^^^^^^^^^^^^^^
```

### writing another array element

```brix compile-error
(main
  (let a (call (of Array F64) 4))
  (for-all (in i (..< 0 3))
    (= ([] a (+ i 1)) 1.0)
  )
)
```

```output
Exception: cannot write another row or element inside for-all: main (for-all) → (= ([] a (+ i 1)) 1.0)
<no file:5>
        (= ([] a (+ i 1)) 1.0)
        ^^^^^^^^^^^^^^^^^^^^^^
```

### writing an unowned TableRow local

```brix compile-error
(import /core/table)

(type + Row (is Struct)
  (prop + x F64)
)

(main
  (let t (call (of Table Row) 4))
  (let first ([] t 0))
  (for-all (in r t)
    (= (. first x) (. r x))
  )
)
```

```output
Exception: cannot write another row inside for-all: main (for-all) → (= (. first x) (. r x))
<no file:12>
        (= (. first x) (. r x))
        ^^^^^^^^^^^^^^^^^^^^^^^
```

### writing an unowned ArrayRow local

```brix compile-error
(type + Pt (is Tuple)
  (prop + x F64)
  (prop + y F64)
)

(main
  (let a (call (of Array Pt) 4))
  (let rows (. a rows))
  (for-all (in r rows)
    (let other ([] rows 0))
    (= (. other x) (. r x))
  )
)
```

```output
Exception: cannot write another row inside for-all: main (for-all) → (= (. other x) (. r x))
<no file:12>
        (= (. other x) (. r x))
        ^^^^^^^^^^^^^^^^^^^^^^^
```

### passing another row to an inline helper that writes it

```brix compile-error
(import /core/table)

(type + Row (is Struct)
  (prop + x F64)
)

(fn-do + set-x _ @inline
  (param row (of TableRow Row))
  (param v F64)
  (= (. row x) v)
)

(main
  (let t (call (of Table Row) 4))
  (for-all (in i (..< 0 3))
    (call set-x ([] t (+ i 1)) 1.0)
  )
)
```

```output
Exception: cannot write another row inside for-all: main (for-all) → ([] t (+ i 1))
<no file:17>
        (call set-x ([] t (+ i 1)) 1.0)
                    ^^^^^^^^^^^^^^
```

### passing a non-own index to an inline helper that writes an array

```brix compile-error
(fn-do + set-at _ @inline
  (param a (of Array F64))
  (param idx Size)
  (param v F64)
  (= ([] a idx) v)
)

(main
  (let a (call (of Array F64) 4))
  (for-all (in i (..< 0 3))
    (call set-at a (+ i 1) 1.0)
  )
)
```

```output
Exception: cannot write another row or element inside for-all: main (for-all) → (+ i 1)
<no file:12>
        (call set-at a (+ i 1) 1.0)
                       ^^^^^^^
```

### writing a global variable

```brix compile-error
(prop + counter I64 (= 0))

(main
  (for-all (in i (..< 0 4))
    (= counter i)
  )
)
```

```output
Exception: cannot write global 'counter' inside for-all: main (for-all) → (= counter i)
<no file:6>
        (= counter i)
        ^^^^^^^^^^^^^
```

### writing a global variable through an inline helper

```brix compile-error
(prop + counter I64 (= 0))

(fn-do + bump _ @inline
  (param v I64)
  (= counter v)
)

(main
  (for-all (in i (..< 0 4))
    (call bump i)
  )
)
```

```output
Exception: cannot write global 'counter' inside for-all: main (for-all) → bump → (= counter v)
<no file:6>
      (= counter v)
      ^^^^^^^^^^^^^
```

### writing a class property

```brix compile-error
(type + Box
  (prop + v I64 (= 0))
)

(main
  (let box (call Box))
  (for-all (in i (..< 0 4))
    (= (. box v) i)
  )
)
```

```output
Exception: cannot write property 'v' inside for-all: main (for-all) → (= (. box v) i)
<no file:9>
        (= (. box v) i)
        ^^^^^^^^^^^^^^^
```

### writing a class property through an inline helper

```brix compile-error
(type + Box
  (prop + v I64 (= 0))
  (fn-do + set-v _ @inline
    (param x I64)
    (= v x)
  )
)

(main
  (let box (call Box))
  (for-all (in i (..< 0 4))
    (call (. box set-v) i)
  )
)
```

```output
Exception: cannot write property 'v' inside for-all: main (for-all) → Box.set-v → (= v x)
<no file:6>
        (= v x)
        ^^^^^^^
```

### writing a range of array elements

```brix compile-error
(main
  (let a (call (of Array F64) 4))
  (let b (call (of Array F64) 2))
  (for-all (in i (..< 0 2))
    (= ([] a (..< 0 2)) b)
  )
)
```

```output
Exception: cannot write a range of elements inside for-all: main (for-all) → (= ([] a (..< 0 2)) b)
<no file:6>
        (= ([] a (..< 0 2)) b)
        ^^^^^^^^^^^^^^^^^^^^^^
```

### writing through a raw pointer

```brix compile-error
(fn-do + write-ptr _
  (param p (of CPointer F64))
  (for-all (in i (..< 0 4))
    (= ([] p i) 1.0)
  )
)

(main
  (let a (call (of Array F64) 4))
  (call write-ptr (. a data))
)
```

```output
Exception: cannot write through a pointer inside for-all: write-ptr (for-all) → (= ([] p i) 1.0)
<no file:5>
        (= ([] p i) 1.0)
        ^^^^^^^^^^^^^^^^
```

### assigning to a for-all loop variable

```brix compile-error
(main
  (for-all (in i (..< 0 4))
    (= i (+ i 1))
  )
)
```

```output
Exception: cannot assign to for-all loop variable 'i': main (for-all) → (= i (+ i 1))
<no file:4>
        (= i (+ i 1))
        ^^^^^^^^^^^^^
```

## Outer locals and reductions

### assigning an outer local without a reduction

```brix compile-error
(main
  (let out 0)
  (for-all (in i (..< 0 4))
    (= out i)
  )
)
```

```output
Exception: cannot assign outer variable 'out' inside for-all; outer locals may change only through reductions (+=, *=, min, max, /and/, /or/): main (for-all) → (= out i)
<no file:5>
        (= out i)
        ^^^^^^^^^
```

### modifying an outer local with a non-reduction compound operator

```brix compile-error
(main
  (let out 10)
  (for-all (in i (..< 0 4))
    (-= out i)
  )
)
```

```output
Exception: cannot assign outer variable 'out' inside for-all; outer locals may change only through reductions (+=, *=, min, max, /and/, /or/): main (for-all) → (-= out i)
<no file:5>
        (-= out i)
        ^^^^^^^^^^
```

### modifying an outer local with subtraction

```brix compile-error
(main
  (let out 10)
  (for-all (in i (..< 0 4))
    (= out (- out i))
  )
)
```

```output
Exception: cannot assign outer variable 'out' inside for-all; outer locals may change only through reductions (+=, *=, min, max, /and/, /or/): main (for-all) → (= out (- out i))
<no file:5>
        (= out (- out i))
        ^^^^^^^^^^^^^^^^^
```

### reading a reduction variable inside for-all

```brix compile-error
(main
  (let total 0)
  (for-all (in i (..< 0 4))
    (let snapshot total)
    (+= total (+ i snapshot))
  )
)
```

```output
Exception: cannot read reduction variable 'total' inside for-all: main (for-all) → total
<no file:5>
        (let snapshot total)
                      ^^^^^
```

### using different reduction operations on the same outer local

```brix compile-error
(main
  (let acc 1)
  (for-all (in i (..< 1 5))
    (+= acc i)
    (*= acc i)
  )
)
```

```output
Exception: reduction variable 'acc' cannot use different operations in one for-all: main (for-all) → (*= acc i)
<no file:6>
        (*= acc i)
        ^^^^^^^^^^
```

### using a local non-intrinsic min helper as a reduction

```brix compile-error
(fn-expr + min F64 @inline
  (param a F64)
  (param b F64)
  (if-expr (< a b) a b)
)

(main
  (let best 10.0)
  (for-all (in i (..< 0 4))
    (= best (call min best (as i F64)))
  )
)
```

```output
Exception: cannot assign outer variable 'best' inside for-all; outer locals may change only through reductions (+=, *=, min, max, /and/, /or/): main (for-all) → (= best (call min best (as i F64)))
<no file:11>
        (= best (call min best (as i F64)))
        ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^
```

## Control flow

### breaking directly out of for-all

```brix compile-error
(main
  (let total 0)
  (for-all (in i (..< 0 4))
    (if (== i 2)
      (break)
    )
    (+= total i)
  )
)
```

```output
Exception: cannot `break` inside for-all: main (for-all) → (break)
<no file:6>
          (break)
          ^^^^^^^
```

### breaking out of an inner loop inside for-all

```brix compile-error
(main
  (let total 0)
  (for-all (in i (..< 0 4))
    (for (in j (..< 0 4))
      (if (== j 2)
        (break)
      )
      (+= total (+ i j))
    )
  )
)
```

```output
Exception: cannot `break` inside for-all: main (for-all) → (break)
<no file:7>
            (break)
            ^^^^^^^
```

### returning directly from for-all

```brix compile-error
(fn-do + run I64
  (for-all (in i (..< 0 4))
    (return i)
  )
  (return 0)
)

(main
  (print (call run))
)
```

```output
Exception: cannot `return` inside for-all: run (for-all) → (return i)
<no file:4>
        (return i)
        ^^^^^^^^^^
```

### returning conditionally with return-if from for-all

```brix compile-error
(fn-do + run I64
  (for-all (in i (..< 0 4))
    (return-if i (if (== i 2)))
  )
  (return 0)
)

(main
  (print (call run))
)
```

```output
Exception: cannot `return-if` inside for-all: run (for-all) → (return-if i (if (== i 2)))
<no file:4>
        (return-if i (if (== i 2)))
        ^^^^^^^^^^^^^^^^^^^^^^^^^^^
```

### using while inside for-all

```brix compile-error
(main
  (let total 0)
  (for-all (in i (..< 0 4))
    (let j 0)
    (while (< j 3)
      (+= total i)
      (+= j 1)
    )
  )
)
```

```output
Exception: cannot use `while` inside for-all; inner loops must be `for` over a loop-invariant integer range: main (for-all)
<no file:6>
        (while (< j 3)
        ^^^^^^^^^^^^^
```

### nesting for-all inside for-all

```brix compile-error
(main
  (let total 0)
  (for-all (in i (..< 0 4))
    (for-all (in j (..< 0 4))
      (+= total (+ i j))
    )
  )
)
```

```output
Exception: cannot nest `for-all` inside another `for-all`: main (for-all) → (for-all (in j (..< 0 4)) …)
<no file:5>
        (for-all (in j (..< 0 4))
        ^^^^^^^^^^^^^^^^^^^^^^^^
```

### inner for over a non-range source

```brix compile-error
(main
  (let xs (call (of Array I64) 3))
  (let total 0)
  (for-all (in i (..< 0 4))
    (for (in x xs)
      (+= total (+ i x))
    )
  )
)
```

```output
Exception: inner loop inside for-all must be `for` over a loop-invariant integer range: main (for-all) → (for (in x xs) …)
<no file:6>
        (for (in x xs)
        ^^^^^^^^^^^^^
```

### inner for with item-dependent bound

```brix compile-error
(main
  (let total 0)
  (for-all (in i (..< 0 4))
    (for (in j (..< 0 i))
      (+= total j)
    )
  )
)
```

```output
Exception: inner loop bound inside for-all must be loop-invariant: main (for-all) → (..< 0 i)
<no file:5>
        (for (in j (..< 0 i))
                   ^^^^^^^^^
```

### inner for with bound depending on a mutated local

```brix compile-error
(main
  (let total 0)
  (for-all (in i (..< 0 4))
    (let n 2)
    (if (> i 1)
      (= n 4)
    )
    (for (in j (..< 0 n))
      (+= total j)
    )
  )
)
```

```output
Exception: inner loop bound inside for-all must be loop-invariant: main (for-all) → (..< 0 n)
<no file:9>
        (for (in j (..< 0 n))
                   ^^^^^^^^^
```

### inner for with non-invariant bound via an inline helper

```brix compile-error
(fn-do + sum-to I64 @inline
  (param n I64)
  (let s 0)
  (for (in j (..< 0 n))
    (+= s j)
  )
  (return s)
)

(main
  (let total 0)
  (for-all (in i (..< 0 4))
    (+= total (call sum-to i))
  )
)
```

```output
Exception: inner loop bound inside for-all must be loop-invariant: main (for-all) → i
<no file:14>
        (+= total (call sum-to i))
                               ^
```

## Raising, suspending, and I/O

### throwing directly inside for-all

```brix compile-error
(main
  (for-all (in i (..< 0 4))
    (throw (call Panic "boom"))
  )
)
```

```output
Exception: cannot raise (`throw`) inside for-all: main (for-all) → (throw (call Panic "boom"))
<no file:4>
        (throw (call Panic "boom"))
        ^^^^^^^^^^^^^^^^^^^^^^^^^^^
```

### throwing inside an inline helper

```brix compile-error
(fn-do + fail _ @inline
  (throw (call Panic "boom"))
)

(main
  (for-all (in i (..< 0 4))
    (call fail)
  )
)
```

```output
Exception: cannot raise (`throw`) inside for-all: main (for-all) → fail → (throw (call Panic "boom"))
<no file:3>
      (throw (call Panic "boom"))
      ^^^^^^^^^^^^^^^^^^^^^^^^^^^
```

### catching errors inside for-all

```brix compile-error
(fn-do + risky I64 (?! IOError) @inline
  (param n I64)
  (return n)
)

(main
  (let total 0)
  (for-all (in i (..< 0 4))
    (let res (catch (call risky i)))
    (+= total i)
  )
)
```

```output
Exception: cannot catch errors inside for-all: main (for-all) → (catch (call risky i))
<no file:10>
        (let res (catch (call risky i)))
                 ^^^^^^^^^^^^^^^^^^^^^^
```

### unwrapping an optional with !! inside for-all

```brix compile-error
(fn-do + run I64
  (param maybe (? I64))
  (let total 0)
  (for-all (in i (..< 0 4))
    (+= total (!! maybe))
  )
  (return total)
)

(main
  (print (call run 1))
)
```

```output
Exception: cannot force-unwrap (`!!`) inside for-all: run (for-all) → (!! maybe)
<no file:6>
        (+= total (!! maybe))
                  ^^^^^^^^^^
```

### yielding inside for-all

```brix compile-error
(fn-do + gen (of Stream I64)
  (for-all (in i (..< 0 4))
    (yield i)
  )
)

(main
  (for (in x (call gen))
    (print x)
  )
)
```

```output
Exception: cannot suspend inside for-all: gen (for-all) → (yield i)
<no file:4>
        (yield i)
        ^^^^^^^^^
```

### reading a channel inside for-all

```brix compile-error
(main
  (let ch (call (of SyncChannel I64)))
  (let total 0)
  (for-all (in i (..< 0 4))
    (+= total (<- ch))
  )
)
```

```output
Exception: cannot suspend inside for-all: main (for-all) → (<- ch)
<no file:6>
        (+= total (<- ch))
                  ^^^^^^^
```

### spawning a task inside for-all

```brix compile-error
(main
  (for-all (in i (..< 0 4))
    (do-new
      (let x i)
    )
  )
)
```

```output
Exception: cannot spawn a task (`do-new`) inside for-all: main (for-all) → (do-new …)
<no file:4>
        (do-new
        ^^^^^^
```

### reading a lazy global inside for-all

```brix compile-error
(prop + lazy-val I64 (:= (call compute)))

(fn-expr + compute I64
  42
)

(main
  (let total 0)
  (for-all (in i (..< 0 4))
    (+= total lazy-val)
  )
)
```

```output
Exception: cannot read lazy global 'lazy-val' inside for-all: main (for-all) → lazy-val
<no file:11>
        (+= total lazy-val)
                  ^^^^^^^^
```

### printing inside for-all

```brix compile-error
(main
  (for-all (in i (..< 0 4))
    (print i)
  )
)
```

```output
Exception: cannot use `print` inside for-all: main (for-all) → (print i)
<no file:4>
        (print i)
        ^^^^^^^^^
```

### calling an effect door inside for-all

```brix compile-error
(import /JaCore/tests.h)

(effect + io-probe
  (claim C:ctest4a)
)

(fn-do + probe I64 (door io-probe) @inline
  (return (call C:ctest4a))
)

(main
  (let total 0)
  (for-all (in i (..< 0 4))
    (+= total (call probe))
  )
)
```

```output
Exception: cannot perform I/O (door of 'io-probe') inside for-all: main (for-all) → (call probe)
<no file:15>
        (+= total (call probe))
                  ^^^^^^^^^^^^
```

## Branching and patterns

### branching on a non-numeric condition in if

```brix compile-error
(fn-do + run I64
  (param maybe (? I64))
  (let total 0)
  (for-all (in i (..< 0 4))
    (if maybe
      (+= total i)
    )
  )
  (return total)
)

(main
  (print (call run 1))
)
```

```output
Exception: for-all condition must be a number or Bool, not Optional'I64: run (for-all) → maybe
<no file:6>
        (if maybe
            ^^^^^
```

### branching on a non-numeric condition in if-expr

```brix compile-error
(fn-do + run I64
  (param maybe (? I64))
  (let total 0)
  (for-all (in i (..< 0 4))
    (+= total (if-expr maybe i 0))
  )
  (return total)
)

(main
  (print (call run 1))
)
```

```output
Exception: for-all condition must be a number or Bool, not Optional'I64: run (for-all) → maybe
<no file:6>
        (+= total (if-expr maybe i 0))
                           ^^^^^
```

### pattern matching in an if condition

```brix compile-error
(fn-do + run I64
  (param maybe (? I64))
  (let total 0)
  (for-all (in i (..< 0 4))
    (if (= (| (: v I64)) maybe)
      (+= total v)
    )
  )
  (return total)
)

(main
  (print (call run 1))
)
```

```output
Exception: cannot use pattern matching in `if` condition inside for-all: run (for-all)
<no file:6>
        (if (= (| (: v I64)) maybe)
        ^^^^^^^^^^^^^^^^^^^^^^^^^^
```

### using match inside for-all

```brix compile-error
(main
  (let total 0)
  (for-all (in i (..< 0 4))
    (match i
      (case 0
        (+= total 1)
      )
      (default
        (+= total i)
      )
    )
  )
)
```

```output
Exception: cannot use `match` inside for-all; branch on numbers with `if` or `if-expr`: main (for-all)
<no file:5>
        (match i
        ^^^^^^^
```

## Other disallowed constructs

### using finally inside for-all

```brix compile-error
(main
  (let total 0)
  (for-all (in i (..< 0 4))
    (finally
      (let x i)
    )
    (+= total i)
  )
)
```

```output
Exception: cannot use `finally` inside for-all: main (for-all)
<no file:5>
        (finally
        ^^^^^^^
```

### using use inside for-all

```brix compile-error
(type + Guard (is Tuple)
  (fn-do + close _ @inline)
)

(main
  (let total 0)
  (for-all (in i (..< 0 4))
    (use (call Guard))
    (+= total i)
  )
)
```

```output
Exception: cannot use `use` inside for-all: main (for-all) → (use (call Guard))
<no file:9>
        (use (call Guard))
        ^^^^^^^^^^^^^^^^^^
```

### using do-with inside for-all

```brix compile-error
(effect + env-world)

(type + Env
  (prop + k I64 (= 1))
)

(main
  (let e (call Env))
  (for-all (in i (..< 0 4))
    (do-with env-world e
      (let x i)
    )
  )
)
```

```output
Exception: cannot use `do-with` inside for-all: main (for-all)
<no file:11>
        (do-with env-world e
        ^^^^^^^^^^^^^^^^^^^
```

### using iterate inside for-all

```brix compile-error
(main
  (for-all (in i (..< 0 4))
    (let it (iterate (in (..< 0 2)) (block each)))
  )
)
```

```output
Exception: cannot use `iterate` inside for-all: main (for-all) → (iterate (in (..< 0 2)) (block each))
<no file:4>
        (let it (iterate (in (..< 0 2)) (block each)))
                ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^
```

## Cross-pass reads

### reading another pass's element of a written array

```brix compile-error
(main
  (let y (call (of Array F64) 4))
  (for-all (in i (..< 1 4))
    (= ([] y i) ([] y (- i 1)))
  )
)
```

```output
Exception: cannot read another pass's element of written container 'y' inside for-all: main (for-all) → ([] y (- i 1))
<no file:5>
        (= ([] y i) ([] y (- i 1)))
                    ^^^^^^^^^^^^^^
```

### reading a constant index of a written array

```brix compile-error
(main
  (let y (call (of Array F64) 4))
  (for-all (in i (..< 0 4))
    (= ([] y i) ([] y 0))
  )
)
```

```output
Exception: cannot read another pass's element of written container 'y' inside for-all: main (for-all) → ([] y 0)
<no file:5>
        (= ([] y i) ([] y 0))
                    ^^^^^^^^
```

### reading a written array with a different range index

```brix compile-error
(main
  (let y (call (of Array F64) 6))
  (for-all (in i (..< 0 4))
    (and-for (in j (..< 1 5))
      (= ([] y i) ([] y j))
    )
  )
)
```

```output
Exception: cannot read another pass's element of written container 'y' inside for-all: main (for-all) → ([] y j)
<no file:6>
          (= ([] y i) ([] y j))
                      ^^^^^^^^
```

### reading another pass's row of a written table column

```brix compile-error
(import /core/table)

(type + Row (is Struct)
  (prop + x F64)
)

(main
  (let t (call (of Table Row) 4))
  (for-all (in i (..< 1 4))
    (= (. ([] t i) x) (. ([] t (- i 1)) x))
  )
)
```

```output
Exception: cannot read another pass's element of written column 't.x' inside for-all: main (for-all) → (. ([] t (- i 1)) x)
<no file:11>
        (= (. ([] t i) x) (. ([] t (- i 1)) x))
                          ^^^^^^^^^^^^^^^^^^^^
```

### reading another pass's element through a table column view of a written table

```brix compile-error
(import /core/table)

(type + Row (is Struct)
  (prop + x F64)
)

(main
  (let t (call (of Table Row) 4))
  (for-all (in i (..< 1 4))
    (= (. ([] t i) x) ([] (. t x) (- i 1)))
  )
)
```

```output
Exception: cannot read another pass's element of written column 't.x' inside for-all: main (for-all) → ([] (. t x) (- i 1))
<no file:11>
        (= (. ([] t i) x) ([] (. t x) (- i 1)))
                          ^^^^^^^^^^^^^^^^^^^^
```

### reading another pass's row of a table written through its loop row

```brix compile-error
(import /core/table)

(type + Row (is Struct)
  (prop + x F64)
)

(main
  (let t (call (of Table Row) 4))
  (for-all (in i (..< 1 4))
    (and-for (in r t)
      (= (. r x) (. ([] t (- i 1)) x))
    )
  )
)
```

```output
Exception: cannot read another pass's element of written column 't.x' inside for-all: main (for-all) → (. ([] t (- i 1)) x)
<no file:12>
          (= (. r x) (. ([] t (- i 1)) x))
                     ^^^^^^^^^^^^^^^^^^^^
```

### reading a detached row of a written table at another pass's index

```brix compile-error
(import /core/table)

(type + Row (is Struct)
  (prop + x F64)
)

(main
  (let t (call (of Table Row) 4))
  (for-all (in i (..< 1 4))
    (let prev ([] t (- i 1)))
    (= (. ([] t i) x) (. prev x))
  )
)
```

```output
Exception: cannot read another pass's row of written container 't' inside for-all: main (for-all) → ([] t (- i 1))
<no file:11>
        (let prev ([] t (- i 1)))
                  ^^^^^^^^^^^^^^
```

### reading a written array via an inline helper at a non-own index

```brix compile-error
(fn-expr + read-prev F64 @inline
  (param arr (of Array F64))
  (param idx Size)
  ([] arr (- idx 1))
)

(main
  (let y (call (of Array F64) 4))
  (for-all (in i (..< 1 4))
    (= ([] y i) (call read-prev y i))
  )
)
```

```output
Exception: cannot read another pass's element of written container 'y' inside for-all: main (for-all) → (call read-prev y i)
<no file:11>
        (= ([] y i) (call read-prev y i))
                    ^^^^^^^^^^^^^^^^^^^^
```

### passing a non-own index to an inline helper that reads a written array

```brix compile-error
(fn-expr + read-at F64 @inline
  (param arr (of Array F64))
  (param idx Size)
  ([] arr idx)
)

(main
  (let y (call (of Array F64) 4))
  (for-all (in i (..< 1 4))
    (= ([] y i) (call read-at y (- i 1)))
  )
)
```

```output
Exception: cannot read another pass's element of written container 'y' inside for-all: main (for-all) → (call read-at y (- i 1))
<no file:11>
        (= ([] y i) (call read-at y (- i 1)))
                    ^^^^^^^^^^^^^^^^^^^^^^^^
```

### reading another pass's element of a written array inside an inline helper

```brix compile-error
(fn-do + shift-step _ @inline
  (param arr (of Array F64))
  (param idx Size)
  (= ([] arr idx) ([] arr (- idx 1)))
)

(main
  (let y (call (of Array F64) 4))
  (for-all (in i (..< 1 4))
    (call shift-step y i)
  )
)
```

```output
Exception: cannot read another pass's element of written container 'arr' inside for-all: main (for-all) → shift-step → ([] arr (- idx 1))
<no file:5>
      (= ([] arr idx) ([] arr (- idx 1)))
                      ^^^^^^^^^^^^^^^^^^
```

### reading a written array through a zipped header with a non-zero-based range

```brix compile-error
(main
  (let y (call (of Array F64) 4))
  (for-all (in i (..< 1 4))
    (and-for (in v y)
      (= ([] y i) v)
    )
  )
)
```

```output
Exception: cannot read another pass's element of written container 'y' inside for-all: main (for-all) → y
<no file:5>
        (and-for (in v y)
                       ^
```

### reading another pass's element of a written global array through an inline helper

```brix compile-error
(prop + g-arr (of Array F64) (= (call (of Array F64) 8)))

(fn-expr + read-g-prev F64 @inline
  (param i Size)
  ([] g-arr (- i 1))
)

(main
  (for-all (in i (..< 1 8))
    (= ([] g-arr i) (call read-g-prev i))
  )
)
```

```output
Exception: cannot read another pass's element of written container 'g-arr' inside for-all: main (for-all) → (call read-g-prev i)
<no file:11>
        (= ([] g-arr i) (call read-g-prev i))
                        ^^^^^^^^^^^^^^^^^^^^
```

### reading another pass's element of a written array through an inline helper's local

```brix compile-error
(fn-do + read-prev F64 @inline
  (param source (of Array F64))
  (param i Size)
  (let items source)
  (return ([] items (- i 1)))
)

(main
  (let values (call (of Array F64) 8))
  (for-all (in i (..< 1 8))
    (= ([] values i) (call read-prev values i))
  )
)
```

```output
Exception: cannot read another pass's element of written container 'values' inside for-all: main (for-all) → (call read-prev values i)
<no file:12>
        (= ([] values i) (call read-prev values i))
                         ^^^^^^^^^^^^^^^^^^^^^^^^^
```

## Managed fields and raw pointer reads

### reading a managed field of a TableRow

```brix compile-error
(import /core/table)

(type + Row (is Struct)
  (prop + name String)
  (prop + x F64)
)

(main
  (let t (call (of Table Row) 4))
  (for-all (in r t)
    (let s (. r name))
  )
)
```

```output
Exception: cannot read managed field 'name' of a row inside for-all: main (for-all) → (. r name)
<no file:12>
        (let s (. r name))
               ^^^^^^^^^^
```

### writing a managed field of a TableRow

```brix compile-error
(import /core/table)

(type + Row (is Struct)
  (prop + name String)
  (prop + x F64)
)

(main
  (let t (call (of Table Row) 4))
  (let label "hi")
  (for-all (in r t)
    (= (. r name) label)
  )
)
```

```output
Exception: cannot write managed field 'name' of a row inside for-all: main (for-all) → (= (. r name) label)
<no file:13>
        (= (. r name) label)
        ^^^^^^^^^^^^^^^^^^^^
```

### reading a class-typed managed field of a TableRow

```brix compile-error
(import /core/table)

(type + Box
  (prop + v F64 (= 0.0))
)

(type + Row (is Struct)
  (prop + box (? Box))
  (prop + x F64)
)

(main
  (let t (call (of Table Row) 4))
  (for-all (in r t)
    (let b (. r box))
  )
)
```

```output
Exception: cannot read managed field 'box' of a row inside for-all: main (for-all) → (. r box)
<no file:16>
        (let b (. r box))
               ^^^^^^^^^
```

### reading a nested struct field containing a managed pointer

```brix compile-error
(import /core/table)

(type + Meta (is Struct)
  (prop + label String)
  (prop + code I64)
)

(type + Row (is Struct)
  (prop + meta Meta)
  (prop + x F64)
)

(main
  (let t (call (of Table Row) 4))
  (for-all (in r t)
    (let c (. (. r meta) code))
  )
)
```

```output
Exception: cannot read managed field 'meta' of a row inside for-all: main (for-all) → (. r meta)
<no file:17>
        (let c (. (. r meta) code))
                  ^^^^^^^^^^
```

### reading a managed field of an ImmutableTableRow

```brix compile-error
(import /core/arena)
(import /core/table)

(type + Row (is Struct)
  (prop + name String)
  (prop + x F64)
)

(main
  (let arena (call Arena 4096))
  (let t (call (of Table Row) arena 4))
  (let imm (call (. t finish)))
  (for-all (in r imm)
    (let s (. r name))
  )
)
```

```output
Exception: cannot read managed field 'name' of a row inside for-all: main (for-all) → (. r name)
<no file:15>
        (let s (. r name))
               ^^^^^^^^^^
```

### reading a managed field of an ArrayRow

```brix compile-error
(type + Row (is Struct)
  (prop + name String)
  (prop + x F64)
)

(main
  (let a (call (of Array Row) 4))
  (for-all (in r (. a rows))
    (let s (. r name))
  )
)
```

```output
Exception: cannot read managed field 'name' of a row inside for-all: main (for-all) → (. r name)
<no file:10>
        (let s (. r name))
               ^^^^^^^^^^
```

### writing a managed field of an ArrayRow

```brix compile-error
(type + Row (is Struct)
  (prop + name String)
  (prop + x F64)
)

(main
  (let a (call (of Array Row) 4))
  (let label "hi")
  (for-all (in r (. a rows))
    (= (. r name) label)
  )
)
```

```output
Exception: cannot write managed field 'name' of a row inside for-all: main (for-all) → (= (. r name) label)
<no file:11>
        (= (. r name) label)
        ^^^^^^^^^^^^^^^^^^^^
```

### reading a managed field of a row inside an inline helper

```brix compile-error
(import /core/table)

(type + Row (is Struct)
  (prop + name String)
  (prop + x F64)
)

(fn-expr + read-name String @inline
  (param r (of TableRow Row))
  (. r name)
)

(main
  (let t (call (of Table Row) 4))
  (for-all (in r t)
    (let s (call read-name r))
  )
)
```

```output
Exception: cannot read managed field 'name' of a row inside for-all: main (for-all) → read-name → (. r name)
<no file:11>
      (. r name)
      ^^^^^^^^^^
```

### writing a managed field of a row inside an inline helper

```brix compile-error
(import /core/table)

(type + Row (is Struct)
  (prop + name String)
  (prop + x F64)
)

(fn-do + write-name _ @inline
  (param r (of TableRow Row))
  (param s String)
  (= (. r name) s)
)

(main
  (let t (call (of Table Row) 4))
  (let label "hi")
  (for-all (in r t)
    (call write-name r label)
  )
)
```

```output
Exception: cannot write managed field 'name' of a row inside for-all: main (for-all) → write-name → (= (. r name) s)
<no file:12>
      (= (. r name) s)
      ^^^^^^^^^^^^^^^^
```

### iterating a managed TableField column

```brix compile-error
(import /core/table)

(type + Row (is Struct)
  (prop + name String)
  (prop + x F64)
)

(main
  (let t (call (of Table Row) 4))
  (for-all (in s (. t name))
    (let copy s)
  )
)
```

```output
Exception: cannot iterate managed field column inside for-all: main (for-all) → (. t name)
<no file:11>
      (for-all (in s (. t name))
                     ^^^^^^^^^^
```

### reading a managed TableField column by index

```brix compile-error
(import /core/table)

(type + Row (is Struct)
  (prop + name String)
  (prop + x F64)
)

(main
  (let t (call (of Table Row) 4))
  (let col (. t name))
  (for-all (in i (..< 0 4))
    (let s ([] col i))
  )
)
```

```output
Exception: cannot read managed field inside for-all: main (for-all) → ([] col i)
<no file:13>
        (let s ([] col i))
               ^^^^^^^^^^
```

### writing a managed TableField column by index

```brix compile-error
(import /core/table)

(type + Row (is Struct)
  (prop + name String)
  (prop + x F64)
)

(main
  (let t (call (of Table Row) 4))
  (let col (. t name))
  (let label "hi")
  (for-all (in i (..< 0 4))
    (= ([] col i) label)
  )
)
```

```output
Exception: cannot write managed field inside for-all: main (for-all) → (= ([] col i) label)
<no file:14>
        (= ([] col i) label)
        ^^^^^^^^^^^^^^^^^^^^
```

### iterating an array of managed elements

```brix compile-error
(main
  (let names (call (of Array String) 4))
  (for-all (in s names)
    (let copy s)
  )
)
```

```output
Exception: cannot iterate array of managed elements inside for-all: main (for-all) → names
<no file:4>
      (for-all (in s names)
                     ^^^^^
```

### reading a managed array element by index

```brix compile-error
(main
  (let names (call (of Array String) 4))
  (for-all (in i (..< 0 4))
    (let s ([] names i))
  )
)
```

```output
Exception: cannot read managed element inside for-all: main (for-all) → ([] names i)
<no file:5>
        (let s ([] names i))
               ^^^^^^^^^^^^
```

### writing a managed array element by index

```brix compile-error
(main
  (let names (call (of Array String) 4))
  (let label "hi")
  (for-all (in i (..< 0 4))
    (= ([] names i) label)
  )
)
```

```output
Exception: cannot write managed element inside for-all: main (for-all) → (= ([] names i) label)
<no file:6>
        (= ([] names i) label)
        ^^^^^^^^^^^^^^^^^^^^^^
```

### gathering a whole row with a managed field

```brix compile-error
(import /core/table)

(type + Row (is Struct)
  (prop + name String)
  (prop + x F64)
)

(main
  (let t (call (of Table Row) 4))
  (for-all (in r t)
    (let copy (as r Row))
  )
)
```

```output
Exception: cannot read managed row of type 'Row' inside for-all: main (for-all) → (as r Row)
<no file:12>
        (let copy (as r Row))
                  ^^^^^^^^^^
```

### writing a whole row with a managed field

```brix compile-error
(import /core/table)

(type + Row (is Struct)
  (prop + name String)
  (prop + x F64)
)

(main
  (let t (call (of Table Row) 4))
  (let item (call Row "hi" 1.0))
  (for-all (in i (..< 0 4))
    (= ([] t i) item)
  )
)
```

```output
Exception: cannot write managed row of type 'Row' inside for-all: main (for-all) → (= ([] t i) item)
<no file:13>
        (= ([] t i) item)
        ^^^^^^^^^^^^^^^^^
```

### reading through a raw pointer

```brix compile-error
(fn-do + read-ptr F64
  (param p (of CPointer F64))
  (let total 0.0)
  (for-all (in i (..< 0 4))
    (+= total ([] p i))
  )
  (return total)
)

(main
  (let a (call (of Array F64) 4))
  (print (call read-ptr (. a data)))
)
```

```output
Exception: cannot read through a pointer inside for-all: read-ptr (for-all) → ([] p i)
<no file:6>
        (+= total ([] p i))
                  ^^^^^^^^
```

### reading through an array data pointer

```brix compile-error
(main
  (let a (call (of Array F64) 4))
  (let total 0.0)
  (for-all (in i (..< 0 4))
    (+= total ([] (. a data) i))
  )
)
```

```output
Exception: cannot read through a pointer inside for-all: main (for-all) → ([] (. a data) i)
<no file:6>
        (+= total ([] (. a data) i))
                  ^^^^^^^^^^^^^^^^^
```

### reading through a raw pointer inside an inline helper

```brix compile-error
(fn-expr + load-ptr F64 @inline
  (param p (of CPointer F64))
  (param i Size)
  ([] p i)
)

(main
  (let a (call (of Array F64) 4))
  (let total 0.0)
  (for-all (in i (..< 0 4))
    (+= total (call load-ptr (. a data) i))
  )
)
```

```output
Exception: cannot read through a pointer inside for-all: main (for-all) → load-ptr → ([] p i)
<no file:5>
      ([] p i)
      ^^^^^^^^
```

## SIMD lane element types

### iterating an Array of F32x4

```brix compile-error
(import /core/lanes)

(main
  (let xs (call (of Array F32x4) 4))
  (let total 0.0f32)
  (for-all (in v xs)
    (+= total (. v x))
  )
)
```

```output
Exception: cannot iterate array of F32x4 inside for-all: row is already SIMD; use a plain `for` loop: main (for-all) → xs
<no file:7>
      (for-all (in v xs)
                     ^^
```

### indexing an Array of F64x2

```brix compile-error
(import /core/lanes)

(main
  (let xs (call (of Array F64x2) 4))
  (let out (call (of Array F64x2) 4))
  (for-all (in i (..< 0 (. xs length)))
    (= ([] out i) ([] xs i))
  )
)
```

```output
Exception: cannot read F64x2 element inside for-all: row is already SIMD; use a plain `for` loop: main (for-all) → ([] xs i)
<no file:8>
        (= ([] out i) ([] xs i))
                      ^^^^^^^^^

Exception: cannot write F64x2 element inside for-all: row is already SIMD; use a plain `for` loop: main (for-all) → (= ([] out i) ([] xs i))
<no file:8>
        (= ([] out i) ([] xs i))
        ^^^^^^^^^^^^^^^^^^^^^^^^
```

### iterating an Array of Mask32x4

```brix compile-error
(import /core/lanes)

(main
  (let ms (call (of Array Mask32x4) 4))
  (let count 0i32)
  (for-all (in m ms)
    (if (. m x)
      (+= count 1i32)
    )
  )
)
```

```output
Exception: cannot iterate array of Mask32x4 inside for-all: row is already SIMD; use a plain `for` loop: main (for-all) → ms
<no file:7>
      (for-all (in m ms)
                     ^^
```

### iterating a TableField column of F32x4

```brix compile-error
(import /core/lanes)
(import /core/table)

(type + Row (is Struct)
  (prop + v F32x4)
)

(main
  (let t (call (of Table Row) 4))
  (let total 0.0f32)
  (for-all (in v (. t v))
    (+= total (. v x))
  )
)
```

```output
Exception: cannot iterate column of F32x4 inside for-all: row is already SIMD; use a plain `for` loop: main (for-all) → (. t v)
<no file:12>
      (for-all (in v (. t v))
                     ^^^^^^^
```

## Non-widenable loops

### unsplittable managed struct constructed in loop body

```brix compile-error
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
  (call copy-tagged xs out)
)
```

```output
Exception: Cannot widen for-all: struct Tagged cannot be split (managed leaves)
<no file:10>
      (for-all (in i (..< 0 (. out length)))
      ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^
```

### leftover call exceeding inliner depth limit

```brix compile-error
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
  (call deep-apply xs)
)
```

```output
Exception: Cannot widen for-all: leftover call to __source__:s17 (inliner depth limit)
<no file:22>
      (for-all (in i (..< 0 (. xs length)))
      ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^
```

### store before a potentially trapping gather bounds check

```brix compile-error
(fn-do _ store-before-gather _
  (param idx (of Array I64))
  (param lut (of Array F32))
  (param out1 (of Array I64))
  (param out2 (of Array F32))
  (for-all (in i (..< 0 (. idx length)))
    (let k ([] idx i))
    (= ([] out1 i) (+ k 100))
    (= ([] out2 i) ([] lut k))
  )
)

(main
  (let idx (call (of Array I64) 4))
  (let lut (call (of Array F32) 4))
  (let out1 (call (of Array I64) 4))
  (let out2 (call (of Array F32) 4))
  (call store-before-gather idx lut out1 out2)
)
```

```output
Exception: Cannot widen for-all: store before a potentially trapping bounds check
<no file:7>
      (for-all (in i (..< 0 (. idx length)))
      ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^
```

### scatter store over an unrelated runtime range bound

```brix compile-error
(fn-do _ write-range _
  (param n Size)
  (param out (of Array I64))
  (for-all (in i (..< 0 n))
    (= ([] out i) (* i 2))
  )
)

(main
  (let out (call (of Array I64) 4))
  (call write-range 4 out)
)
```

```output
Exception: Cannot widen for-all: scatter store to indexed row
<no file:5>
      (for-all (in i (..< 0 n))
      ^^^^^^^^^^^^^^^^^^^^^^^^
```

### unconvertible varying branch containing an inner loop

```brix compile-error
(fn-do _ branch-loop _
  (param xs (of Array F32))
  (param out (of Array F32))
  (for-all (in i (..< 0 (. xs length)))
    (let x ([] xs i))
    (let acc 0.0f32)
    (if (> x 0.0f32)
      (for (in k (..< 0 4))
        (+= acc x)
      )
    )
    (= ([] out i) acc)
  )
)

(main
  (let xs (call (of Array F32) 4))
  (let out (call (of Array F32) 4))
  (call branch-loop xs out)
)
```

```output
Exception: Cannot widen for-all: varying branch cannot be if-converted (contains loop); varying branch cannot be if-converted (varying loop condition; varying loop exit; contains loop)
<no file:5>
      (for-all (in i (..< 0 (. xs length)))
      ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^
```

### unmapped operation in loop body

```brix compile-error
(import /core/intrinsics)

(fn-do _ clz-loop _
  (param xs (of Array U64))
  (param out (of Array U64))
  (for-all (in i (..< 0 (. xs length)))
    (= ([] out i) (as (call count-leading-zeros ([] xs i)) U64))
  )
)

(main
  (let xs (call (of Array U64) 4))
  (let out (call (of Array U64) 4))
  (call clz-loop xs out)
)
```

```output
Exception: Cannot widen for-all: op has no lane mapping yet: count-leading-zeros
<no file:7>
      (for-all (in i (..< 0 (. xs length)))
      ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^
```

### non-widenable struct containing multiple F32x4 fields gets normal widening error

```brix compile-error
(import /core/lanes)

(type + Mat2x4 (is Struct)
  (prop + c0 F32x4)
  (prop + c1 F32x4)
)

(fn-do _ add-mats _
  (param a (of Array Mat2x4))
  (param b (of Array Mat2x4))
  (param out (of Array Mat2x4))
  (for-all (in i (..< 0 (. a length)))
    (= ([] out i) (call Mat2x4 (+ (. ([] a i) c0) (. ([] b i) c0)) (+ (. ([] a i) c1) (. ([] b i) c1))))
  )
)

(main
  (let a (call (of Array Mat2x4) 4))
  (let b (call (of Array Mat2x4) 4))
  (let out (call (of Array Mat2x4) 4))
  (call add-mats a b out)
)
```

```output
Exception: Cannot widen for-all: strided own-item access (stride 32 for 16-byte element); op has no lane mapping yet: unsupported element load (f32x4)
<no file:13>
      (for-all (in i (..< 0 (. a length)))
      ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^
```

### empty for-all loop body cannot be widened

```brix compile-error
(main
  (for-all (in i (..< 0 4))
  )
)
```

```output
Exception: Cannot widen for-all: loop body has no vectorizable operations
<no file:3>
      (for-all (in i (..< 0 4))
      ^^^^^^^^^^^^^^^^^^^^^^^^
```

### non-widenable for-all in an imported module is reported

```brix compile-error
(import ./helper)

(main
  (let xs (call (of Array U64) 4))
  (let out (call (of Array U64) 4))
  (call bad-helper xs out)
)
```

```brix file=helper.bx
(import /core/intrinsics)

(fn-do + bad-helper _
  (param xs (of Array U64))
  (param out (of Array U64))
  (for-all (in i (..< 0 (. xs length)))
    (= ([] out i) (as (call count-leading-zeros ([] xs i)) U64))
  )
)
```

```output
Exception: Cannot widen for-all: op has no lane mapping yet: count-leading-zeros
<helper.bx:6>
      (for-all (in i (..< 0 (. xs length)))
      ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^
```
