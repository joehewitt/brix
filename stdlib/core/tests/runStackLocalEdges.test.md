# Stack local edges

```brix
(prop + current _ @stack (= 10))
(blank)

(main
  (do-with current 20
    (print current)
  )
  (print current)
)
```

```output
20
10
```

```brix
(prop + current _ @stack (= 5))
(blank)

(main
  (print (call scoped))
  (print current)
)

(fn-do + scoped Int
  (do-with current 99
    (return current)
  )
)
```

```output
99
5
```

```brix crash
(prop + current Int @stack)
(blank)

(main
  (= current 4)
)
```

```output
Exception: Stack-local variable 'current' can only be rebound with do with
<no file:6>
      (= current 4)
      ^^^^^^^^^^^^^
```

```brix crash
(prop + current Int @stack)
(blank)

(main
  (print current)
)
```

```output
Exception: Stack-local variable 'current' is not bound
<no file:6>
      (print current)
             ^^^^^^^
```

```brix crash
(prop + current Int @stack)
(blank)

(main
  (print (call read-current))
)

(fn-expr + read-current Int
  current
)
```

```output
Exception: Stack-local variable 'current' is not bound: main → read-current
<no file:10>
      current
      ^^^^^^^
```

```brix
(prop + current Int @stack)
(blank)

(main
  (let first (? (of Getter Int)))
  (let second (? (of Getter Int)))
  (do-with current 1
    (let captured (=> () current))
    (= first (as captured (of Getter Int)))
  )
  (do-with current 2
    (let captured (=> () current))
    (= second (as captured (of Getter Int)))
  )
  (blank)
  (print (call first))
  (print (call second))
)
```

```output
1
2
```

```brix
(prop + current Int @stack)
(prop + unused String @stack)
(blank)

(main
  (do-with current 73
    (do-new
      (print current)
    )
  )
)
```

```output
73
```

```brix
(prop + current Int @stack)
(blank)

(main
  (let read (? (of Getter Int)))
  (do-with current 64
    (let captured (=> () (call read-current)))
    (= read (as captured (of Getter Int)))
  )
  (blank)
  (print (call read))
)

(fn-expr + read-current Int
  current
)
```

```output
64
```

```brix
(prop + current _ @stack (= 5))
(blank)

(main
  (let read (? (of Getter Int)))
  (do-with current 64
    (let captured (=> () (call read-current)))
    (= read (as captured (of Getter Int)))
  )
  (blank)
  (print (call read))
  (print current)
)

(fn-expr + read-current Int
  current
)
```

```output
64
5
```

```brix
(prop + current _ @stack (= 5))
(blank)

(main
  (let results (of SyncChannel Int))
  (do-with current 81
    (do-new
      (<- results (call read-current))
    )
  )
  (blank)
  (print (<- results))
  (print current)
)

(fn-expr + read-current Int
  current
)
```

```output
81
5
```

```brix
(prop + current Int @stack)
(blank)

(main
  (do-with current 91
    (print (call odd 3))
  )
)

(fn-do + odd Int
  (param n Int)
  (return (call even (- n 1)))
)

(fn-do + even Int
  (param n Int)
  (if (== n 0)
    (return current)
  )
  (return (call odd (- n 1)))
)
```

```output
91
```

```brix compile-error
(prop + current Int @stack)
(blank)

(main
  (let reader (as (call Impl) Reader))
  (print (call (. reader read)))
)

(type + Reader (is Interface)
  (fn-expr + read Int)
)

(type + Impl
  (implements Reader)
  (fn-expr + read Int
    current
  )
)
```

```output
Exception: Stack-local variable 'current' is not bound: main → Reader.read → Impl.read
<no file:17>
        current
        ^^^^^^^
```

```brix compile-error
(prop + current Int @stack)
(blank)

(main
  (let base Base (call Derived))
  (print (call (. base value)))
)

(type + Base
  (fn-do + This _)
  (fn-expr + value Int
    0
  )
)

(type + Derived (is Base)
  (fn-do + This _)
  (fn-expr + value Int
    current
  )
)
```

```output
Exception: Stack-local variable 'current' is not bound: main → Base.value → Derived.value
<no file:20>
        current
        ^^^^^^^
```

```brix compile-error
(prop + current Int @stack)
(blank)

(main
  (let get (of Getter Int) read-current)
  (do-with current 4
    (print (call get))
  )
)

(fn-expr + read-current Int
  current
)
```

```output
Exception: Stack-local variable 'current' cannot be read through a function value: read-current
<no file:6>
      (let get (of Getter Int) read-current)
               ^^^^^^^^^^^^^^^
```

```brix compile-error
(prop + current Int @stack)
(blank)

(main
  (let get (=> () current))
  (do-with current 4
    (print (call get))
  )
)
```

```output
Exception: Stack-local variable 'current' is not bound: main → (closure)
<no file:6>
      (let get (=> () current))
                      ^^^^^^^
```

```brix compile-error
(prop + current Int @stack)
(blank)

(main
  (print (call made))
)

(fn-do + made Int
  (let get (=> () current))
  (return (call get))
)
```

```output
Exception: Stack-local variable 'current' is not bound: main → made → (closure)
<no file:10>
      (let get (=> () current))
                      ^^^^^^^
```

```brix
(prop + current Int @stack)
(blank)

(main
  (let reader (as (call Impl) Reader))
  (do-with current 4
    (print (call (. reader read)))
    (let get (=> () (+ current 1)))
    (print (call get))
  )
  (print (call made 7))
)

(type + Reader (is Interface)
  (fn-expr + read Int)
)

(type + Impl
  (implements Reader)
  (fn-expr + read Int
    current
  )
)

(fn-do + made Int
  (param n Int)
  (do-with current n
    (let get (=> () (* current 2)))
    (return (call get))
  )
  (return 0)
)
```

```output
4
5
14
```

```brix compile-error
(prop + first Int @stack)
(prop + second Int @stack)
(blank)

(main
  (print (+ first second))
)
```

```output
Exception: Stack-local variable 'first' is not bound
<no file:7>
      (print (+ first second))
                ^^^^^

Exception: Stack-local variable 'second' is not bound
<no file:7>
      (print (+ first second))
                      ^^^^^^
```

### Tuple property default reading a stack-local property

```brix
(prop _ depth Int @stack (= 0))

(type + Event (is Tuple)
  (prop + name String)
  (prop + level Int (= depth))
)

(main
  (print (. (call Event "a") level))
  (let make (? (fn-type Event)))
  (do-with depth 7
    (print (. (call Event "b") level))
    (= make (=> () (call Event "c")))
  )
  (print (. (call make) level))
  (do-with depth 99
    (print (. (call make) level))
  )
)
```

```output
0
7
7
7
```

```brix
(prop _ depth Int @stack)

(type + Event (is Tuple)
  (prop + name String)
  (prop + level Int (= depth))
)

(main
  (print (. (call Event "explicit" 42) level))
  (do-with depth 7
    (print (. (call Event "default") level))
  )
)
```

```output
42
7
```

```brix compile-error
(prop _ depth Int @stack)

(type + Event (is Tuple)
  (prop + name String)
  (prop + level Int (= depth))
)

(main
  (print (. (call Event "a") level))
)
```

```output
Exception: Stack-local variable 'depth' is not bound: main → Event.This → Event.level
<no file:6>
      (prop + level Int (= depth))
                           ^^^^^
```

### Class eager and lazy property defaults reading a stack-local property and closures holding one

```brix
(prop _ tag String @stack (= "none"))

(fn-expr + read-tag String
  tag
)

(type + Holder
  (prop + prefix String)
  (prop + eager-val String (= tag))
  (prop + lazy-val String (:= tag))
  (prop + eager-fn (fn-type String) (= (=> () (str prefix ":" (call read-tag)))))
  (prop + eager-bare (fn-type String) (= (=> () (call read-tag))))
  (prop + lazy-fn (fn-type String) (:= (=> () (str prefix ":" (call read-tag)))))
  (prop + lazy-bare (fn-type String) (:= (=> () (call read-tag))))
  (fn-do + This _
    (param prefix _)
  )
)

(main
  (let h (? Holder))
  (do-with tag "ctor"
    (= h (call Holder "p"))
  )
  (print (. h eager-val))
  (print (call (. h eager-fn)))
  (print (call (. h eager-bare)))
  (let lf (? (fn-type String)))
  (let lb (? (fn-type String)))
  (let lv "")
  (do-with tag "lazy"
    (= lv (. h lazy-val))
    (= lf (. h lazy-fn))
    (= lb (. h lazy-bare))
  )
  (print lv)
  (print (call lf))
  (print (call lb))
)
```

```output
ctor
p:ctor
ctor
lazy
p:lazy
lazy
```

```brix
(prop _ current Int @stack (= 0))

(type + Boxed
  (prop + value Int (:= current))
)

(main
  (let b (call Boxed))
  (let read (? (fn-type Int)))
  (do-with current 23
    (= read (=> () (. b value)))
  )
  (print (call read))
)
```

```output
23
```

```brix compile-error
(prop _ depth Int @stack)

(type + LiveHolder
  (prop + x Int (= 1))
  (prop + sum Int (= (+ #x depth)))
)

(main
  (do-with depth 7
    (let h (call LiveHolder))
    (print (. h sum))
  )
)
```

```output
Exception: Stack-local variable 'depth' is not bound
<no file:6>
      (prop + sum Int (= (+ #x depth)))
                               ^^^^^
```

### Parameter default reading a stack-local property

```brix
(prop _ depth Int @stack (= 1))

(fn-expr + with-default Int
  (param d Int (= depth))
  d
)

(main
  (print (call with-default))
  (let f (? (fn-type Int)))
  (do-with depth 7
    (print (call with-default))
    (= f (=> () (call with-default)))
  )
  (print (call f))
  (do-with depth 99
    (print (call f))
  )
)
```

```output
1
7
7
7
```

### Markup branch and loop holding a stack-local property across updates

```brix
(import /core/tests/support/markup-fixtures)

(prop _ label String @stack (= "default"))

(fn-expr + read-label String
  label
)

(type + Pane (is Box)
  (prop + show _ (= true))
  (prop + items (list String) (= (list "a")))
  (content
    (<> This
      (if #show
        (<> TextBox (value: (call read-label)))
      )
      (for (in item #items)
        (<> TextBox (value: (str item ":" (call read-label))))
      )
    )
  )
)

(main
  (let pane (? Pane))
  (do-with label "bound"
    (= pane (call Pane))
  )
  (do-with label "other"
    (= (. pane show) false)
    (= (. pane show) true)
    (= (. pane items) (list "x" "y"))
  )
  (let branch (!! (. pane %first-child)))
  (print (. (as (!! (. branch %first-child)) TextBox) text))
  (let loop (!! (. branch %next-sibling)))
  (for (in child (. loop children))
    (print (. (as child TextBox) text))
  )
)
```

```output
bound
x:bound
y:bound
```

### Subscriber loop holding a stack-local property

```brix
(prop _ tag String @stack (= "default"))
(prop _ events (of AsyncChannel String))

(fn-expr + read-tag String
  tag
)

(main
  (do-with tag "sub"
    (for (on item events)
      (print (str item ":" (call read-tag)))
    )
  )
  (do-with tag "pub"
    (<- events "ev")
  )
)
```

```output
ev:sub
```

### Lazy global in a module with no statements holding a stack-local property in a closure

```brix
(import ./helper)

(main
  (do-with helper-tag "bound"
    (print (call helper-action))
  )
  (print (call helper-action))
)
```

```brix file=helper.bx
(prop + helper-tag String @stack (= "default"))

(fn-expr + read-helper String
  helper-tag
)

(prop + helper-action (fn-type String) (:= (=> () (call read-helper))))
```

```output
bound
bound
```

### Interface and overridden method called from a closure holding a stack-local property

```brix
(prop _ current Int @stack (= 0))

(type + Reader (is Interface)
  (fn-expr + read Int)
)

(type + Impl
  (implements Reader)
  (fn-expr + read Int
    current
  )
)

(type + Base
  (fn-do + This _)
  (fn-expr + value Int
    0
  )
)

(type + Derived (is Base)
  (fn-do + This _)
  (fn-expr + value Int
    current
  )
)

(main
  (let r Reader (call Impl))
  (let b Base (call Derived))
  (let f1 (? (fn-type Int)))
  (let f2 (? (fn-type Int)))
  (do-with current 11
    (= f1 (=> () (call (. r read))))
    (= f2 (=> () (call (. b value))))
  )
  (print (call f1))
  (print (call f2))
  (do-with current 99
    (print (call f1))
    (print (call f2))
  )
)
```

```output
11
11
11
11
```
