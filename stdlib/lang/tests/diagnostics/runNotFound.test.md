# Not found

Not-found errors name what is missing, the module that declares it, or a close match

### type in an unimported core module

```brix crash
(main
  (let b (call Bitmap))
)
```

```output
Exception: Type "Bitmap" not found; it is declared in /core/bitmap, which this module does not import. Add the import /core/bitmap
<no file:3>
      (let b (call Bitmap))
                   ^^^^^^
```

### type arguments given to an imported type that takes none

```brix crash
(import /core/markup)
(blank)

(main
  (let shelf (call Shelf))
)

(type + Shelf (is (of MarkupNode Shelf)))
```

```output
Exception: Type "MarkupNode" takes no type arguments; write MarkupNode alone
<no file:9>
    (type + Shelf (is (of MarkupNode Shelf)))
                      ^^^^^^^^^^^^^^^^^^^^^
```

### more type arguments than a type takes

```brix crash
(main
  (let items (of List Int Int Int) (list))
)
```

```output
Exception: Type "List" takes at most 2 type arguments, and 3 are given
<no file:3>
      (let items (of List Int Int Int) (list))
                 ^^^^^^^^^^^^^^^^^^^^^
```

### misspelled local

```brix crash
(main
  (let value 3)
  (print (+ valeu 1))
)
```

```output
Exception: Name "valeu" not found; did you mean "value"?
<no file:4>
      (print (+ valeu 1))
                ^^^^^
```

### misspelled property

```brix crash
(main
  (let text "abc")
  (print (. text lenght))
)
```

```output
Exception: String has no property "lenght"; did you mean "length"?
<no file:4>
      (print (. text lenght))
             ^^^^^^^^^^^^^^^
```

### misspelled method

```brix crash
(main
  (print (call (. (call Counter) incremnt)))
)

(type + Counter
  (prop + count _ (= 0))
  (fn-do + increment _
    (+= count 1)
  )
)
```

```output
Exception: Counter has no method "incremnt"; did you mean "increment"?
<no file:3>
      (print (call (. (call Counter) incremnt)))
             ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^
```

### misspelled function

```brix crash
(main
  (print (call greer))
)

(fn-expr + greet _
  "hi"
)
```

```output
Exception: Function "greer" not found; did you mean "greet"?
<no file:3>
      (print (call greer))
             ^^^^^^^^^^^^
```

### misspelled type

```brix crash
(main
  (let s (call Strng "a"))
)
```

```output
Exception: Type "Strng" not found; did you mean "String"?
<no file:3>
      (let s (call Strng "a"))
                   ^^^^^
```

### short names get no suggestion

```brix crash
(main
  (let a 1)
  (print b)
)
```

```output
Exception: Name "b" not found
<no file:4>
      (print b)
             ^
```

### property of an optional

```brix crash
(main
  (let text (? String) "abc")
  (print (. text length))
)
```

```output
Exception: Property "length" is read from String?, which may be null; unwrap it first with "(!! …)" or "(?. …)"
<no file:4>
      (print (. text length))
             ^^^^^^^^^^^^^^^
```

### property of an optional read in a property's value

```brix crash
(main
  (let row (call Row))
  (print (. row tip))
)

(type + Alert (is Tuple)
  (prop + text String)
)

(type + Row
  (prop + alert (? Alert) (= null))
  (prop + tip String (= (. alert text)))
)
```

```output
Exception: Property "text" is read from Alert?, which may be null; unwrap it first with "(!! …)" or "(?. …)"
<no file:13>
      (prop + tip String (= (. alert text)))
                            ^^^^^^^^^^^^^^
```

### property of an optional a test narrowed, read after a conversion that runs code

```brix crash
(main
  (let row (call Row))
  (print (call (. row line)))
)

(type + Alert (is Tuple)
  (prop + n Int)
  (prop + text String)
)

(type + Row
  (prop + alert (? Alert) (= null))
  (fn-expr + line String
    (if-expr (!= alert null) (str (as (. alert n) String) (. alert text)) "")
  )
)
```

```output
Exception: Property "alert" was tested earlier, but code ran since that may change it, so the test no longer holds here; bind the property to a local before testing it, and read the local
<no file:15>
        (if-expr (!= alert null) (str (as (. alert n) String) (. alert text)) "")
                                                                 ^^^^^
```

### property of an optional a condition tested, read after a call on the condition's right side

```brix crash
(main
  (let box (call Box))
  (= (. box label) "abc")
  (call (. box show))
)

(type + Box
  (prop + label (? String))
  (fn-do + show _
    (if (and label (call touch))
      (print (. label length))
    )
  )
  (fn-do + touch Bool
    (= label null)
    (return true)
  )
)
```

```output
Exception: Property "length" is read from String?, which may be null; unwrap it first with "(!! …)" or "(?. …)"
<no file:12>
          (print (. label length))
                 ^^^^^^^^^^^^^^^^
```

### property of a captured optional that is assigned again, tested only outside the closure

```brix crash
(main
  (let region (? String) null)
  (= region "abc")
  (if region
    (let measure (=> () (. region length)))
    (print (call measure))
  )
)
```

```output
Exception: Property "length" is read from String?, which may be null; unwrap it first with "(!! …)" or "(?. …)"
<no file:6>
        (let measure (=> () (. region length)))
                            ^^^^^^^^^^^^^^^^^
"region" is assigned after it is declared, so a test outside a nested function does not hold inside it; test it inside, or test a copy:
<no file:3>
      (let region (? String) null)
```

### property of a captured optional, tested only where the closure is called

```brix crash
(main
  (call show "abc")
)

(fn-do _ show _
  (param region (? String))
  (let measure (=> () (. region length)))
  (if region
    (print (call measure))
  )
)
```

```output
Exception: Property "length" is read from String?, which may be null; unwrap it first with "(!! …)" or "(?. …)"
<no file:8>
      (let measure (=> () (. region length)))
                          ^^^^^^^^^^^^^^^^^
"region" is tested where this function is called, not where it is made, so the test does not hold inside it; test it inside, or make the function where the test holds:
<no file:7>
      (param region (? String))
```

### property of an optional a closure assigns, read after a call that may run the closure

```brix crash
(main
  (let region (? String) null)
  (let clear (=> () :do (= region null)))
  (call clear)
  (= region "abc")
  (if (and region (call is-ready clear))
    (print (. region length))
  )
)

(fn-do _ is-ready Bool
  (param before (fn-type Void))
  (call before)
  (return true)
)
```

```output
Exception: Property "length" is read from String?, which may be null; unwrap it first with "(!! …)" or "(?. …)"
<no file:8>
        (print (. region length))
               ^^^^^^^^^^^^^^^^^
"region" is assigned by another function, so a test of it holds only until code runs that may call that function; test a copy:
<no file:3>
      (let region (? String) null)
```

### method of an optional

```brix crash
(main
  (let counter (? Counter) (call Counter))
  (call (. counter increment))
)

(type + Counter
  (prop + count _ (= 0))
  (fn-do + increment _
    (+= count 1)
  )
)
```

```output
Exception: Method "increment" is called on Counter?, which may be null; unwrap it first with "(!! …)" or "(?. …)"
<no file:4>
      (call (. counter increment))
      ^^^^^^^^^^^^^^^^^^^^^^^^^^^^
```

### method of an optional called through ?. with arguments it does not accept

```brix crash
(main
  (let counter (? Counter) (call Counter))
  (call (?. counter increment) 2)
)

(type + Counter
  (prop + count _ (= 0))
  (fn-do + increment _
    (+= count 1)
  )
)
```

```output
Exception: No method "increment" of Counter accepts (I64); it is declared as "increment"
<no file:4>
      (call (?. counter increment) 2)
      ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^
```

### property of an optional a test narrowed, read after a store to a property a read typed later tracks

```brix crash
(main
  (let holder (call Holder))
  (= (. holder options) (call Options))
  (call (. holder run))
  (let view (call View holder))
)

(type + Options
  (prop + name _ (= "x"))
)

(type + Holder
  (prop + options (? Options))
  (prop + flag _ (= false))
  (fn-do + run _
    (if options
      (= flag true)
      (print (. options name))
    )
  )
)

(type + View
  (prop + holder Holder)
  (prop + shown _ (= (str (. holder #flag))))
  (fn-do + This _
    (param holder _)
  )
)
```

```output
Exception: Property "name" is read from Options?, which may be null; unwrap it first with "(!! …)" or "(?. …)"
<no file:19>
          (print (. options name))
                 ^^^^^^^^^^^^^^^^
```

### interface constructor

```brix crash
(main
  (print (call Shape))
)

(type + Shape (is Interface)
  (fn-expr + sides I32)
)
```

```output
Exception: Shape is an interface, so it has no constructor; construct a class that is Shape
<no file:3>
      (print (call Shape))
                   ^^^^^
```

### type in a loaded module this one does not import, named by its relative path

```brix crash
(import ./lib/shapes)
(blank)

(main
  (let s (call Square))
)
```

```brix file=lib/shapes.bx
(import ./square)

(fn-expr + shape-count I32
  1
)
```

```brix file=lib/square.bx
(type + Square
  (prop + side _ (= 1))
)
```

```output
Exception: Type "Square" not found; it is declared in ./lib/square, which this module does not import. Add the import ./lib/square
<no file:6>
      (let s (call Square))
                   ^^^^^^
```

### private function of another module

```brix crash
(import ./lib/tools)
(blank)

(main
  (print (call secret))
)
```

```brix file=lib/tools.bx
(fn-expr _ secret I32
  1
)
```

```output
Exception: Function "secret" is private, declared with _, so only its own module can call it
<no file:6>
      (print (call secret))
             ^^^^^^^^^^^^^
```

### slot outlet of a type this module cannot see

```brix crash
(main
  (<> Panel)
)

(type + MarkNode
  (implements (of MarkupParent MarkNode))
  (prop + first-child (? MarkNode))
  (fn-expr + markup-content MarkNode
    (param child MarkNode)
    child
  )
  (fn-do + markup-attach-child _
    (param child MarkNode)
    (param anchor (? MarkNode))
    (= first-child child)
  )
)

(type + Panel (is MarkNode)
  (content
    (+<> Nowhere (id: header))
  )
)
```

```output
Exception: Type "Nowhere" not found
<no file:22>
        (+<> Nowhere (id: header))
             ^^^^^^^
```

### element of a class from another module whose slot outlet type is not found

```brix crash
(import ./lib/panel)
(blank)

(main
  (<> Panel)
)
```

```brix file=lib/panel.bx
(type + MarkNode
  (implements (of MarkupParent MarkNode))
  (prop + first-child (? MarkNode))
  (fn-expr + markup-content MarkNode
    (param child MarkNode)
    child
  )
  (fn-do + markup-attach-child _
    (param child MarkNode)
    (param anchor (? MarkNode))
    (= first-child child)
  )
)

(type + Panel (is MarkNode)
  (content
    (+<> Nowhere (id: header))
  )
)
```

```output
Exception: Type "Nowhere" not found
<lib/panel.bx:17>
        (+<> Nowhere (id: header))
             ^^^^^^^
```

### "each" read where nothing gives an item is named, with what gives one.

```brix crash
(prop + m _
  (machine
    (state idle)
    (state busy (trigger if (> each 1)))
  )
)
```

```output
Exception: Name "each" not found, as nothing here gives an item; "each" reads the item of a stage, a loop, a callback or a trigger
<no file:5>
        (state busy (trigger if (> each 1)))
                                   ^^^^
```

### unimported math function names the re-exporting module

```brix crash
(main
  (print (call pow 2.0 3.0))
)
```

```output
Exception: Function "pow" not found; it is declared in /math, which this module does not import. Add the import /math
<no file:3>
      (print (call pow 2.0 3.0))
             ^^^^^^^^^^^^^^^^^^
```

### unimported function in loaded re-exporting module omits exported submodule

```brix crash
(import ./lib/holder)
(blank)

(main
  (print (call calc 1.0))
)
```

```brix file=lib/holder.bx
(import ./all)

(fn-expr + hold I32
  1
)
```

```brix file=lib/all.bx
(export ./part)

(fn-expr + calc F64
  (param x F64)
  x
)
```

```brix file=lib/part.bx
(fn-expr + calc F32
  (param x F32)
  x
)
```

```output
Exception: Function "calc" not found; it is declared in ./lib/all, which this module does not import. Add the import ./lib/all
<no file:6>
      (print (call calc 1.0))
             ^^^^^^^^^^^^^^^
```

### pow as a method of a number names the power operator

```brix crash
(main
  (let x 2.0)
  (print (call (. x pow) 3.0))
)
```

```output
Exception: F64 has no method "pow"; write "(%% a b)" to raise a to the power b
<no file:4>
      (print (call (. x pow) 3.0))
             ^^^^^^^^^^^^^^^^^^^^
```

### in Brix, an unknown function reports not found

```brix crash
(main (print (str (call nonexistent 2.0 3.0))))
```

```output
Exception: Function "nonexistent" not found
<no file:2>
    (main (print (str (call nonexistent 2.0 3.0))))
                      ^^^^^^^^^^^^^^^^^^^^^^^^^^
```
