# Members

Errors about members, cases and overrides name the type, the member, the declaration involved, and the fix

### a property declared twice

```brix crash
(main
  (print (. (call Thing) a))
)

(type + Thing
  (prop + a _ (= 1))
  (prop + a _ (= 2))
)
```

```output
Exception: Thing declares "a" twice (first on line 7); remove one of them, or rename it
<no file:8>
      (prop + a _ (= 2))
      ^^^^^^^^^^^^^^^^^^
```

### an override that states a type

```brix crash
(main
  (let base Source (call Narrow))
  (print (. base value))
)

(type + Source
  (fn-expr + value I32 :get
    1
  )
)

(type + Narrow (is Source)
  (fn-expr + value I32 :get
    7
  )
)
```

```output
Exception: "value" is inherited from Source, so it keeps the type it has there and cannot state its own; remove "I32"
<no file:14>
      (fn-expr + value I32 :get
      ^^^^^^^^^^^^^^^^^^^^^^^^
```

### an arrow override that states a type, reported on its own line

```brix crash
(main
  (let base Source (call Narrow))
  (print (. base value))
)

(type + Source
  (prop + value I32 (=> 1))
)

(type + Narrow (is Source)
  (prop + value I32 (=> 7))
  (prop + other _ (=> 2))
)
```

```output
Exception: "value" is inherited from Source, so it keeps the type it has there and cannot state its own; remove "I32"
<no file:12>
      (prop + value I32 (=> 7))
      ^^^^^^^^^^^^^^^^^^^^^^^^^
```

### an override stored differently from the property it overrides

```brix crash
(main
  (let base (as (call Thing) Base))
  (print (. base a))
)

(type + Base
  (prop + a _ (= "Base"))
)

(type + Thing (is Base)
  (prop + a _ (:= "Thing"))
)
```

```output
Exception: "a" is inherited from Base, which declares it with "=", so declare it with "=" here too, not with ":="
<no file:12>
      (prop + a _ (:= "Thing"))
      ^^^^^^^^^^^^^^^^^^^^^^^^^
```

### a misspelled case of an enum

```brix crash
(main
  (let kind (. Kind thrid))
)

(type + Kind (is U32)
  (variant first (= 0))
  (variant third (= 1))
)
```

```output
Exception: Kind has no case "thrid"; did you mean "third"?
<no file:3>
      (let kind (. Kind thrid))
                ^^^^^^^^^^^^^^
```

### a misspelled case named by its symbol alone

```brix crash
(main
  (let kind Kind .thrid)
)

(type + Kind (is U32)
  (variant first (= 0))
  (variant third (= 1))
)
```

```output
Exception: Case ".thrid" not found; did you mean ".third"?
<no file:3>
      (let kind Kind .thrid)
                     ^^^^^^
```

### a case named in full that its type does not have, in the arm of a match

The error names the type written, also over an optional of it, another union that holds it, and what
`catch` gives.

```brix crash
(main
  (print (call plain (. Shape dot)))
  (print (call optional (. Shape dot)))
  (print (call holder (. Shape dot)))
  (print (call caught 0))
)

(fn-expr _ plain String
  (param shape Shape)
  (match shape
    (case (. Shape square)
      "square"
    )
    (default
      "other"
    )
  )
)

(fn-expr _ optional String
  (param shape (? Shape))
  (match shape
    (case (call (. Shape square) side)
      (str "square " side)
    )
    (default
      "other"
    )
  )
)

(fn-expr _ holder String
  (param item Item)
  (match item
    (case (: shape (. Shape square))
      (str "square " (. shape name))
    )
    (default
      "other"
    )
  )
)

(fn-expr _ caught String
  (param n Int)
  (match (catch (call load n))
    (case (. Shape square)
      "square"
    )
    (default
      "other"
    )
  )
)

(fn-do _ load Shape (?! Error)
  (param n Int)
  (throw (call Error "none") (if (== n 0)))
  (return (. Shape dot))
)

(type _ Shape (is Union)
  (variant circle (tuple Int))
  (variant dot)
)

(type _ Item (is Union)
  (variant String)
  (variant Shape)
)
```

```output
Exception: Case ".square" not found in Shape
<no file:12>
        (case (. Shape square)
              ^^^^^^^^^^^^^^^^

Exception: Case ".square" not found in Shape
<no file:24>
        (case (call (. Shape square) side)
              ^^^^^^^^^^^^^^^^^^^^^^^^^^^^

Exception: Case ".square" not found in Shape
<no file:36>
        (case (: shape (. Shape square))
                       ^^^^^^^^^^^^^^^^

Exception: Case ".square" not found in Shape
<no file:48>
        (case (. Shape square)
              ^^^^^^^^^^^^^^^^
```

### a case named in full that its type does not have, after "is"

```brix crash
(main
  (print (call plain (. Shape dot)))
  (print (call optional (. Shape dot)))
  (print (call holder (. Shape dot)))
)

(fn-expr _ plain Bool
  (param shape Shape)
  (is shape (. Shape square))
)

(fn-expr _ optional Bool
  (param shape (? Shape))
  (is-not shape (. Shape square))
)

(fn-expr _ holder Bool
  (param item Item)
  (is item (. Shape square))
)

(type _ Shape (is Union)
  (variant circle (tuple Int))
  (variant dot)
)

(type _ Item (is Union)
  (variant String)
  (variant Shape)
)
```

```output
Exception: Case ".square" not found in Shape
<no file:10>
      (is shape (. Shape square))
                ^^^^^^^^^^^^^^^^

Exception: Case ".square" not found in Shape
<no file:15>
      (is-not shape (. Shape square))
                    ^^^^^^^^^^^^^^^^

Exception: Case ".square" not found in Shape
<no file:20>
      (is item (. Shape square))
               ^^^^^^^^^^^^^^^^
```

### a case named in full that an enum, a generic union or a type with no cases does not have

```brix crash
(main
  (print (call enum (. Kind first)))
  (print (call generic (. (of Maybe Int) none)))
  (print (call number 3))
)

(fn-expr _ enum Bool
  (param kind Kind)
  (is kind (. Kind thrid))
)

(fn-expr _ generic Bool
  (param maybe (of Maybe Int))
  (is maybe (. Maybe any))
)

(fn-expr _ number Bool
  (param count Int)
  (is count (. Int max))
)

(type _ Kind (is U32)
  (variant first (= 0))
  (variant third (= 1))
)

(type _ (of Maybe Value) (is Union)
  (variant some (tuple Value))
  (variant none)
)
```

```output
Exception: Case ".thrid" not found in Kind
<no file:10>
      (is kind (. Kind thrid))
               ^^^^^^^^^^^^^^

Exception: Case ".any" not found in Maybe
<no file:15>
      (is maybe (. Maybe any))
                ^^^^^^^^^^^^^

Exception: Case ".max" not found: I64 has no cases
<no file:20>
      (is count (. Int max))
                ^^^^^^^^^^^
```

### a case named alone whose type is in a module this one does not import

```brix crash
(import ./lib/rows)
(blank)

(main
  (let kind .second)
  (print (as kind U32))
)
```

```brix file=lib/rows.bx
(import ./kinds)

(fn-expr + first-kind Kind
  (. Kind first)
)
```

```brix file=lib/kinds.bx
(type + Kind (is U32)
  (variant first (= 0))
  (variant second (= 1))
)
```

```output
Exception: Case ".second" belongs to Kind, which this module does not import, so the case cannot be named alone; write "Kind.second" and add the import ./lib/kinds
<no file:6>
      (let kind .second)
                ^^^^^^^
```

### optional chaining on a value that is never null

```brix crash
(main
  (let thing (call Thing))
  (call (?. thing show))
)

(type + Thing
  (fn-do + show _
    (print "shown")
  )
)
```

```output
Exception: "thing" is Thing, which is never null, so it needs no "?"; write "(call (. thing show))"
<no file:4>
      (call (?. thing show))
      ^^^^^^^^^^^^^^^^^^^^^^
```

### a member two extensions declare

```brix crash
(import /core/table)
(blank)

(main
  (let rows (call (of Table Node) 1))
  (= ([] rows 0) (call (. Node literal) 1))
  (print (call (. ([] rows 0) conflict)))
)

(type + Literal (is Tuple)
  (prop + value U32)
)

(type + Node (is Union)
  (variant literal Literal)
)

(extend + Node
  (fn-expr + conflict String
    "logical"
  )
)

(extend + (of TableRow Node)
  (fn-expr + conflict String
    "physical"
  )
)
```

```output
Exception: More than one extension declares "conflict" for TableRow'Node, so the call is ambiguous; remove or rename all but one of them
<no file:8>
      (print (call (. ([] rows 0) conflict)))
             ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^
```

### an interface getter without a body that a class does not implement

```brix crash
(main
  (let source Source (call Lines))
  (print (. source revision))
)

(type + Source (is Interface)
  (fn-expr + revision U64 :get)
)

(type + Lines
  (implements Source)
)
```

```output
Exception: Lines does not implement "revision", which Source declares without a body; declare "revision" in Lines
<no file:11>
    (type + Lines
    ^^^^^^^^^^^^
Interface:
<no file:8>
      (fn-expr + revision U64 :get)
```

### a called interface method without a body or a result that a class does not implement

```brix compile-error
(main
  (let source Source (call Lines))
  (call (. source reset))
  (call (. source pour) 4)
)

(type + Pouring (is Interface)
  (fn-expr + pour _ (?! Error)
    (param count I64)
  )
)

(type + Source (is Interface)
  (implements Pouring)
  (fn-do + reset _)
)

(type + Lines
  (implements Source)
)
```

```output
Exception: Lines does not implement "pour", which Pouring declares without a body; declare "pour" in Lines
<no file:19>
    (type + Lines
    ^^^^^^^^^^^^
Interface:
<no file:9>
      (fn-expr + pour _ (?! Error)
```

### a constructor's "lazy" initializer that calls a method of the object

```brix crash
(main
  (print (. (call Steps) first))
)

(type + Steps
  (prop + first String)
  (fn-do + This _
    (lazy first (call add-step "Check"))
  )
  (fn-do + add-step String
    (param title String)
    (return (str "step " title))
  )
)
```

```output
Exception: A "lazy" initializer runs before the object exists, so it cannot call "add-step", a method of Steps; compute the value from the constructor's parameters, or assign it in the constructor's body
<no file:9>
        (lazy first (call add-step "Check"))
                    ^^^^^^^^^^^^^^^^^^^^^^^
```

### a property's value that calls a method of the object

```brix crash
(main
  (print (. (call Steps) first))
)

(type + Steps
  (prop + first _ (= (call add-step "Check")))
  (fn-do + add-step String
    (param title String)
    (return (str "step " title))
  )
)
```

```output
Exception: A property's value is computed before the object exists, so it cannot call "add-step", a method of Steps; declare the property without a value and assign it in a constructor's body
<no file:7>
      (prop + first _ (= (call add-step "Check")))
                         ^^^^^^^^^^^^^^^^^^^^^^^
```

### a live markup loop under a host that makes no region for it

```brix compile-error
(main
  (<> Shelf (id: shelf)
    (for (in title (. shelf #titles))
      (<> Book (value: title))
    )
  )
)

(type + Book
  (implements (of MarkupParent Book))
  (prop + title String)
  (fn-do + This _
    (param title _)
  )
)

(type + Shelf
  (implements (of MarkupParent Book))
  (prop + titles (list String))
)
```

```output
Exception: Markup loop host Shelf must declare markup-make-region, or extend MarkupNode
<no file:4>
        (for (in title (. shelf #titles))
        ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^
```

### a live markup branch under a host that makes no region for it

```brix compile-error
(main
  (<> Shelf (id: shelf)
    (if #open
      (<> Book (value: "Dune"))
    )
  )
)

(type + Book
  (implements (of MarkupParent Book))
  (prop + title String)
  (fn-do + This _
    (param title _)
  )
)

(type + Shelf
  (implements (of MarkupParent Book))
  (prop + open _ (= true))
)
```

```output
Exception: Markup branch host Shelf must declare markup-make-region, or extend MarkupNode
<no file:4>
        (if #open
        ^^^^^^^^
```

### a row of a keyed markup loop that is only a call that reads its item

```brix compile-error
(main
  (<> Box (id: box)
    (for (in title (. box #titles) (keyed-by title))
      (call make title)
    )
  )
)

(type + Box (is MarkupNode)
  (prop + titles (list String))
)

(fn-do + make Box
  (param title String)
  (return (call Box))
)
```

```output
Exception: A row of a keyed loop that reads its item must be an element; put this call inside one, such as a Box
<no file:5>
          (call make title)
          ^^^^^^^^^^^^^^^^^
```

### a row of a keyed markup loop that is only a call, with a name that is not found

```brix compile-error
(main
  (<> Box (id: box)
    (for (in title (. box #titles) (keyed-by title))
      (call make titel title)
    )
  )
)

(type + Box (is MarkupNode)
  (prop + titles (list String))
)

(fn-do + make Box
  (param title String)
  (param label String)
  (return (call Box))
)
```

```output
Exception: Name "titel" not found; did you mean "title"?
<no file:5>
          (call make titel title)
                     ^^^^^
```

### in Brix, a member read from a value that may be null names the unwrap in Brix

```brix crash
(type + Box
  (prop + n _ (= 2))
)

(main
  (let box (? Box) (call Box))
  (print (str (. box n)))
)
```

```output
Exception: Property "n" is read from Box?, which may be null; unwrap it first with "(!! …)" or "(?. …)"
<no file:8>
      (print (str (. box n)))
                  ^^^^^^^^^
```

### a number with no suffix that the cases of a union take as different types

```brix crash
(main
  (let item Item (call (. Item left) (call Left 10)))
  (print (call (. item scaled) 2))
)

(type + Left (is Tuple)
  (prop + value I32)
  (fn-expr + scaled Float
    (param by Float)
    (* (as value Float) by)
  )
)

(type + Right (is Tuple)
  (prop + value Float)
  (fn-expr + scaled Float
    (param by Int)
    (* value by)
  )
)

(type + Item (is Union)
  (variant left Left)
  (variant right Right)
)
```

```output
Exception: Union cases take this literal as different types: F64 for case 'left' and I64 for case 'right'; write "2i32"
<no file:4>
      (print (call (. item scaled) 2))
                                   ^
```

### tracking a property of an item in an untracked markup for loop

```brix compile-error
(import /core/markup)

(type + Row
  (prop + name String (= ""))
)

(type + Item (is MarkupNode)
  (prop + label String (= ""))
)

(type + Box (is MarkupNode)
  (prop + items (list Row) (= (list (call Row))))
  (content
    (<> This
      (for (in item items)
        (<> Item
          (= label (. item #name))
        )
      )
    )
  )
)

(main
  (let b (call Box))
)
```

```output
Exception: Loop item "item" cannot be tracked because this markup "for" iterates over an untracked source "items"; track the source with "#" (as in "#items", using a tracked List or Table) or read without "#"
<no file:18>
              (= label (. item #name))
                          ^^^^
```

### tracking the loop item itself in an untracked markup for loop

```brix compile-error
(import /core/markup)

(type + Item (is MarkupNode)
  (prop + label String (= ""))
)

(type + Box (is MarkupNode)
  (prop + items (list String) (= (list "a")))
  (content
    (<> This
      (for (in item items)
        (<> Item (= label #item))
      )
    )
  )
)

(main
  (let b (call Box))
)
```

```output
Exception: Loop item "item" cannot be tracked because this markup "for" iterates over an untracked source "items"; track the source with "#" (as in "#items", using a tracked List or Table) or read without "#"
<no file:13>
            (<> Item (= label #item))
                              ^^^^^
```

### tracking state inside an untracked markup for loop clause

```brix compile-error
(import /core/markup)

(type + Item (is MarkupNode)
  (prop + label String (= ""))
)

(type + Box (is MarkupNode)
  (prop + flag Bool (= true))
  (prop + items (list String) (= (list "a")))
  (content
    (<> This
      (for (in item items (when #flag))
        (<> Item (= label item))
      )
    )
  )
)

(main
  (let b (call Box))
)
```

```output
Exception: A markup "for" over an untracked source "items" runs only once and cannot react to tracked reads; track the source with "#" (as in "#items", using a tracked List or Table) or remove "#"
<no file:13>
          (for (in item items (when #flag))
          ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^
```

### a markup loop source that converts to Collection instead of implementing it

```brix compile-error
(import /core/markup)

(type + Wrap
  (prop + items (list String) (= (list "a")))
  (fn-to-expr + (of Collection String)
    items
  )
)

(type + Item (is MarkupNode)
  (prop + label String (= ""))
)

(type + Box (is MarkupNode)
  (prop + wrap Wrap (= (call Wrap)))
  (content
    (<> This
      (for (in item #wrap)
        (<> Item (= label item))
      )
    )
  )
)

(main
  (let b (call Box))
)
```

```output
Exception: Markup loop source Wrap converts to Collection rather than implementing it; use a concrete tracked List or Collection, or convert it before the loop
<no file:19>
          (for (in item #wrap)
          ^^^^^^^^^^^^^^^^^^^
```

### a property whose type has no default constructor, omitted when constructing a markup class

```brix compile-error
(import /core/table)

(type _ Row (is Struct)
  (prop + value I32)
)

(type _ Buffer
  (prop + rows (of ImmutableTable Row))
  (fn-do + This _
    (param rows (of ImmutableTable Row))
  )
)

(type _ Holder (is MarkupRoot)
  (prop + buffer Buffer)
)

(main
  (let holder (<> Holder))
  (print (. holder buffer rows length))
)
```

```output
Exception: buffer has type Buffer, which has no default constructor to give it its first value; give it a value, or make it optional
<no file:16>
      (prop + buffer Buffer)
      ^^^^^^^^^^^^^^^^^^^^^^
```

### calling a class whose property has no default constructor with no arguments

```brix compile-error
(import /core/table)

(type _ Row (is Struct)
  (prop + value I32)
)

(type _ Buffer
  (prop + rows (of ImmutableTable Row))
  (fn-do + This _
    (param rows (of ImmutableTable Row))
  )
)

(main
  (let buffer (call Buffer))
  (print (. buffer rows length))
)
```

```output
Exception: No constructor of Buffer accepts (); its declared constructors are "Buffer(rows ImmutableTable'Row)"
<no file:16>
      (let buffer (call Buffer))
                        ^^^^^^
```

### an uninitialized local whose type has no default constructor

```brix compile-error
(import /core/table)

(type _ Row (is Struct)
  (prop + value I32)
)

(main
  (let rows (of ImmutableTable Row))
  (print (. rows length))
)
```

```output
Exception: No constructor of ImmutableTable matches these arguments; its constructors are private, declared with _, so only its own module can call them
<no file:9>
      (let rows (of ImmutableTable Row))
                    ^^^^^^^^^^^^^^
```
